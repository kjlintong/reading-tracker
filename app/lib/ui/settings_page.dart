import 'dart:async';
import 'dart:io';
import 'dart:convert';
import '../app_info.dart';
import '../l10n/app_loc.dart';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:reading_tracker/services/update_checker.dart';
import '../ai/ai_client.dart';
import '../ai/llm_protocol.dart';
import '../ai/search_client.dart';
import '../data/category_prefs.dart';
import '../l10n/app_localizations.dart';
import '../models/enums.dart';
import '../providers.dart';
import '../services/auto_shelve.dart';
import '../services/app_paths.dart';
import '../services/auto_backup.dart';
import '../services/plan_reminder.dart';
import '../services/system_settings.dart';
import 'backup_page.dart';
import 'theme.dart';
import '../l10n/language_names.dart';

/// 设置页。
///
/// 所有密钥由用户自填并只存本地数据库，App 不内置、不上传任何凭证。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key, this.updateChecker});

  /// 「检查更新」的执行器。留空则用默认实现（真实 GitHub API）。
  ///
  /// 之所以留这个口子：**Dio 的超时定时器是 `Future.delayed`**，
  /// 在 widget 测试的 FakeAsync 里会成为 pending timer 并让用例必挂
  /// ——即使断言全过。真实网络请求在 widget 测试里本就不成立，
  /// 所以测试注入带 mock adapter 的实例（同 `update_checker_test.dart`）。
  final UpdateChecker? updateChecker;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage>
    with WidgetsBindingObserver {
  late final TextEditingController _wereadKey;
  late final TextEditingController _llmKey;
  late final TextEditingController _llmBase;
  late final TextEditingController _llmModel;
  late final TextEditingController _searchKey;
  late final TextEditingController _searchEndpoint;
  late final TextEditingController _searchHeaders;
  late LlmProtocol _protocol;

  bool _obscure = true;

  /// 文本框自动保存的防抖。停下打字才落库，避免每敲一个字都写一次库。
  Timer? _saveDebounce;

  /// 微信读书（第三方渠道）验证结果
  bool? _wereadOk;
  String? _wereadText;

  /// 搜索服务连通性测试结果。
  bool? _searchOk;
  String? _searchText;

  /// 大模型连通性测试结果（测试 / 拉取模型共用）
  bool? _llmOk;
  String? _llmText;

  /// 提醒链路的体检结果。null = 还没查出来（面板显示为「检查中」）。
  ReminderDiagnostics? _remindDiag;

  String? _busy;

  /// 自动备份：立即备份的忙状态 / 结果提示 / 上次备份展示
  bool _backupBusy = false;
  String? _backupNote;
  bool _backupOk = true;
  String? _lastBackupDisplay;

  @override
  void initState() {
    super.initState();
    // 从系统设置页改完权限回来，面板要能反映新状态。
    WidgetsBinding.instance.addObserver(this);
    // 自动搁置开关：把存储里的值同步进 provider，避免「上次关了但重开又显示开」。
    ref.read(repoProvider).getSetting(AutoShelve.enabledKey).then((v) {
      ref.read(autoShelveEnabledProvider.notifier).state = (v ?? 'true') == 'true';
    });
    // 自动备份开关与周期：同理，避免「上次关了重开又显示开」。
    ref.read(repoProvider).getSetting(AutoBackup.enabledKey).then((v) {
      ref.read(autoBackupEnabledProvider.notifier).state = (v ?? 'true') == 'true';
    });
    ref.read(repoProvider).getSetting(AutoBackup.intervalKey).then((v) {
      ref.read(autoBackupIntervalProvider.notifier).state =
          int.tryParse(v ?? '') ?? 7;
    });
    ref.read(repoProvider).getSetting(AutoBackup.lastRunKey).then((v) {
      if (mounted) setState(() => _lastBackupDisplay = _fmtBackupTime(v));
    });
    _wereadKey = TextEditingController(text: ref.read(wereadKeyProvider) ?? '');
    _llmKey = TextEditingController(text: ref.read(llmKeyProvider) ?? '');
    _llmBase = TextEditingController(text: ref.read(llmBaseUrlProvider));
    _llmModel = TextEditingController(text: ref.read(llmModelProvider));
    _searchKey = TextEditingController(text: ref.read(searchKeyProvider) ?? '');
    _searchEndpoint =
        TextEditingController(text: ref.read(searchEndpointProvider));
    _searchHeaders =
        TextEditingController(text: ref.read(searchHeadersProvider));
    _protocol = ref.read(llmProtocolProvider);
    // 体检走平台通道（插件 + 系统设置页），首帧之后再查，别挡住界面。
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadReminderDiag());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _saveDebounce?.cancel();
    _wereadKey.dispose();
    _llmKey.dispose();
    _llmBase.dispose();
    _llmModel.dispose();
    _searchKey.dispose();
    _searchEndpoint.dispose();
    _searchHeaders.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 用户去系统设置改完权限再回来：重新体检一次，面板要如实反映。
    if (state == AppLifecycleState.resumed) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadReminderDiag());
    }
  }

  /// 查一次提醒链路的体检结果。
  Future<void> _loadReminderDiag() async {
    try {
      final d = await ref.read(planReminderProvider).diagnose();
      if (!mounted) return;
      setState(() => _remindDiag = d);
    } catch (_) {
      // 查不到就保持「未知」，面板显示为不可用——总比报错好。
    }
  }

  /// 把备份周期（天）映射成界面文案。
  String _intervalLabel(int days) {
    switch (days) {
      case 1:
        return appLoc.autoBackupEveryDay;
      case 3:
        return appLoc.autoBackupEvery3Days;
      case 7:
        return appLoc.autoBackupEveryWeek;
      case 14:
        return appLoc.autoBackupEvery2Weeks;
      case 30:
        return appLoc.autoBackupEveryMonth;
      default:
        return '$days';
    }
  }

  /// 把存储里的 ISO 时间格式化成「YYYY-MM-DD HH:MM」，空则返回「从未」。
  String _fmtBackupTime(String? iso) {
    if (iso == null || iso.isEmpty) return appLoc.autoBackupNever;
    final t = DateTime.tryParse(iso);
    if (t == null) return appLoc.autoBackupNever;
    final y = t.year;
    final m = t.month.toString().padLeft(2, '0');
    final d = t.day.toString().padLeft(2, '0');
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  /// 立即触发一次备份（绕过间隔限制），并就地反馈结果。
  Future<void> _backupNow() async {
    setState(() => _backupBusy = true);
    try {
      final res = await AutoBackup.runIfDue(
        ref.read(repoProvider),
        force: true,
      );
      if (!mounted) return;
      if (res.status == AutoBackupStatus.done) {
        final iso =
            await ref.read(repoProvider).getSetting(AutoBackup.lastRunKey);
        setState(() {
          _lastBackupDisplay = _fmtBackupTime(iso);
          _backupNote = appLoc.autoBackupSaved(path: res.path ?? '');
          _backupOk = true;
        });
      } else if (res.status == AutoBackupStatus.failed) {
        setState(() {
          _backupNote = appLoc.autoBackupFailed(error: res.error ?? '');
          _backupOk = false;
        });
      } else {
        setState(() {
          _backupNote = appLoc.autoBackupSaved(path: res.path ?? '');
          _backupOk = true;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _backupNote = appLoc.autoBackupFailed(error: e.toString());
        _backupOk = false;
      });
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  /// 文本框改动后自动保存（防抖）。用户不用再手动点「保存配置」。
  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 700), _save);
  }

  /// 把当前所有填写内容落到本地库。
  ///
  /// 自动保存走这里（[toast]=false 静默），「测试 / 拉取」前也会显式调一次，
  /// 保证「测到什么就存什么」这条口径不因改成自动保存而失效。
  Future<void> _save({bool toast = false}) async {
    await saveSetting(ref, 'weread_key', _wereadKey.text.trim());
    await saveSetting(ref, 'llm_key', _llmKey.text.trim());
    await saveSetting(ref, 'llm_base_url', _llmBase.text.trim());
    await saveSetting(ref, 'llm_model', _llmModel.text.trim());
    await saveSetting(ref, 'llm_protocol', _protocol.name);
    await saveSetting(ref, 'search_key', _searchKey.text.trim());
    await saveSetting(ref, 'search_endpoint', _searchEndpoint.text.trim());
    await saveSetting(ref, 'search_headers', _searchHeaders.text.trim());
    if (toast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
         SnackBar(content: Text(appLoc.s_72cca1f6)),
      );
    }
  }

  /// 用「输入框当前的值」构造客户端，而不是用已保存的配置——
  /// 用户填完就想点测试，不该被迫先保存一次再测。
  LlmClient _formClient() => LlmClient(
        dio: ref.read(dioProvider),
        apiKey: _llmKey.text.trim(),
        baseUrl: _llmBase.text.trim(),
        model: _llmModel.text.trim(),
        protocol: _protocol,
      );

  /// 检查更新进行中。期间禁用按钮，避免并发点出多个请求。
  bool _checkingUpdate = false;

  /// 检查有没有新版本，并把结果弹给用户看。
  ///
  /// ## 为什么不静默失败
  ///
  /// 「检查更新」最坏的失败方式不是报错，而是**假装成功**：
  /// 网络不通时若直接 return，用户会以为「检查过了，没有新版」，
  /// 于是永远停在旧版本上却不知道为什么。所以每一条非「已是最新」
  /// 的路径都必须给用户一个可见的说法（错误弹窗或新版弹窗）。
  Future<void> _checkUpdate() async {
    setState(() => _checkingUpdate = true);
    UpdateInfo? info;
    UpdateCheckError? failure;
    try {
      info = await (widget.updateChecker ?? UpdateChecker()).checkForUpdate();
    } on UpdateCheckException catch (e) {
      failure = e.kind;
    } catch (e) {
      // Dio 之外的异常（格式转换等）同样要有个说法，
      // 归到 network 类：用户能采取的动作只有「检查网络重试」。
      failure = UpdateCheckError.network;
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }

    if (!mounted) return;
    if (failure != null) {
      await _showUpdateDialog(_UpdateDialogData.failed(failure));
      return;
    }
    if (info == null) return;
    await _showUpdateDialog(
      info.isUpdateAvailable
          ? _UpdateDialogData.available(info)
          : _UpdateDialogData.upToDate(info),
    );
  }

  Future<void> _showUpdateDialog(_UpdateDialogData data) async {
    final l10n = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(data.title(l10n)),
        content: ConstrainedBox(
          // 更新说明可能很长，不限高会把按钮顶出屏幕。
          constraints: const BoxConstraints(maxHeight: 380, maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: data.body(l10n),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          if (data.actionUrl != null)
            FilledButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                _openExternal(data.actionUrl!.toString());
              },
              child: Text(data.actionLabel(l10n)),
            ),
        ],
      ),
    );
    if (data.showFailureSnackBar) {
      messenger.showSnackBar(
          SnackBar(content: Text(updateErrorText(data.failureKind!))));
    }
  }

  /// 打开应用外部的链接：打赏页、开发者主页、隐私政策。
  ///
  /// 这些地址全部是 [AppInfo] 里的编译期常量，不存在用户输入，
  /// 因此不需要再做「是不是合法 URL」的格式校验——唯一可能的失败
  /// 是设备上没有可用的浏览器，那时给一句可读的提示即可。
  Future<void> _openExternal(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) throw StateError('no app available to open $url');
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(_readable(e))));
    }
  }

  void _applyPreset(LlmPreset p) {
    setState(() {
      _protocol = p.protocol;
      _llmBase.text = p.baseUrl;
      _llmModel.text = p.model;
      _llmKey.clear();
      _wereadOk = null;
      _wereadText = null;
      _llmOk = null;
      _llmText = null;
    });
    _save();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(appLoc.s_b6477017(name: p.name))),
    );
  }

  Future<void> _pullModels() async {
    setState(() {
      _busy = appLoc.s_533f5118;
      _llmOk = null;
      _llmText = null;
    });
    try {
      final models = await _formClient().listModels();
      if (!mounted) return;
      final picked = await _pickModel(models);
      if (!mounted) return;
      if (picked != null) {
        setState(() {
          _llmModel.text = picked.id;
          _llmOk = true;
          _llmText = appLoc.s_648219b9(id: picked.id);
        });
      } else {
        setState(() => _llmText = appLoc.s_baf95794(length: models.length));
      }
    } catch (e) {
      if (mounted) setState(() => _llmText = _readable(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _testLlm() async {
    setState(() {
      _busy = appLoc.s_e37cab47;
      _llmOk = null;
      _llmText = null;
    });
    // 先落库再测：测通了什么，存下来的就是什么
    await _save(toast: false);
    try {
      final ping = await _formClient().testConnection();
      if (!mounted) return;
      setState(() {
        _llmOk = true;
        _llmText = appLoc.s_c17c1a05(model: ping.model, latencyMs: ping.latencyMs, reply: ping.reply);
      });
    } catch (e) {
      if (mounted) setState(() => _llmText = _readable(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _testWeread() async {
    setState(() {
      _busy = appLoc.s_5df0d12b;
      _wereadOk = null;
      _wereadText = null;
    });
    await _save(toast: false);
    try {
      final n = await ref.read(wereadGatewayProvider).ping();
      if (mounted) {
        setState(() {
          _wereadOk = true;
          _wereadText = appLoc.s_bd245b07(n: n);
        });
      }
    } catch (e) {
      if (mounted) setState(() => _wereadText = _readable(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// 搜索服务连通性测试。
  ///
  /// 用**输入框当前的值**构造客户端，而不是已保存的配置——
  /// 用户填完就想点测试，不该被迫先保存一次再测。
  SearchClient _formSearchClient() {
    var headers = <String, String>{};
    final raw = _searchHeaders.text.trim();
    if (raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          headers = {
            for (final e in decoded.entries)
              if (e.key is String && e.value != null)
                e.key as String: e.value.toString(),
          };
        }
      } catch (_) {
        // 头写坏了就当没有——测试本身要能给出可读的错误。
      }
    }
    return SearchClient(
      dio: ref.read(dioProvider),
      apiKey: _searchKey.text.trim(),
      endpoint: _searchEndpoint.text.trim(),
      extraHeaders: headers,
    );
  }

  Future<void> _testSearch() async {
    setState(() {
      _busy = appLoc.s_5df0d12b;
      _searchOk = null;
      _searchText = null;
    });
    await _save(toast: false);
    try {
      final hits = await _formSearchClient().search('三体', count: 3);
      if (!mounted) return;
      setState(() {
        _searchOk = true;
        _searchText = appLoc.searchTestOk(n: hits.length);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searchOk = false;
        _searchText = _readable(e);
      });
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// 把异常翻成人能看懂的一句话。DioException 的原始字符串
  /// （`[unknown]: null Error: HttpException: ...`）对用户毫无意义。
  static String _readable(Object e) {
    if (e is LlmException) return e.toString();
    if (e is StateError) return e.message;
    if (e is DioException) {
      final host = e.requestOptions.uri.host;
      return switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.connectionError =>
          appLoc.s_73f89115(host: host),
        DioExceptionType.receiveTimeout => appLoc.s_9038e16e,
        DioExceptionType.badResponse =>
          appLoc.s_e0710bf5(statusCode: e.response?.statusCode, e: _bodyOf(e)),
        _ => appLoc.s_24d6c7ae(name: e.message ?? e.type.name),
      };
    }
    return e.toString();
  }

  static String _bodyOf(DioException e) {
    final d = e.response?.data;
    if (d is Map) {
      final err = d['error'];
      if (err is Map && err['message'] != null) return '${err['message']}';
      for (final k in ['message', 'msg', 'detail']) {
        if (d[k] != null) return '${d[k]}';
      }
    }
    final s = d?.toString() ?? '';
    return s.length <= 120 ? s : '${s.substring(0, 120)}…';
  }

  Future<LlmModel?> _pickModel(List<LlmModel> models) {
    return showModalBottomSheet<LlmModel>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        var keyword = '';
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final list = keyword.isEmpty
                ? models
                : models
                    .where((m) => m.id.toLowerCase().contains(keyword.toLowerCase()))
                    .toList();
            return SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.75,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      autofocus: false,
                      decoration:  InputDecoration(
                        hintText: appLoc.s_4d3eb2b3,
                        prefixIcon: Icon(Icons.search, size: 20),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setSheet(() => keyword = v.trim()),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Text(appLoc.s_17d94005(length: models.length),
                            style: const TextStyle(fontSize: 12, color: Colors.grey)),
                        const Spacer(),
                         Text(appLoc.s_a48ae43a,
                            style: TextStyle(fontSize: 12, color: Colors.grey)),
                      ],
                    ),
                  ),
                  const Divider(height: 16),
                  Expanded(
                    child: ListView.builder(
                      itemCount: list.length,
                      itemBuilder: (ctx, i) {
                        final m = list[i];
                        final selected = m.id == _llmModel.text.trim();
                        return ListTile(
                          dense: true,
                          selected: selected,
                          leading: Icon(
                            selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                            size: 18,
                          ),
                          title: Text(m.id, style: const TextStyle(fontSize: 13)),
                          subtitle: m.displayName == null || m.displayName == m.id
                              ? null
                              : Text(m.displayName!,
                                  style: const TextStyle(fontSize: 11)),
                          onTap: () => Navigator.pop(ctx, m),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = S.of(context);
    final presets = llmPresets;
    final ocrEnhance = ref.watch(ocrEnhanceProvider);
    final imageLlmConsent = ref.watch(imageLlmConsentProvider);
    final autoShelveEnabled = ref.watch(autoShelveEnabledProvider);
    final autoBackupEnabledAB = ref.watch(autoBackupEnabledProvider);
    final autoBackupIntervalAB = ref.watch(autoBackupIntervalProvider);
    final themeId = ref.watch(appThemeProvider);
    final brightness = ref.watch(appBrightnessProvider);
    final locale = ref.watch(appLocaleProvider);

    return Scaffold(
      appBar: AppBar(title:  Text(appLoc.s_b5c7b82d)),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              /* ---------------------- 外观 ---------------------- */
              // 整页顺序按「多久会用到一次」排，不按功能归属排：
              //   ① 外观 / 语言 / 分类 —— 装完就想调的，一屏之内；
              //   ② 大模型 / 截图识别 —— 用得上的能力配置，且识别依赖 ① 之外
              //      的同一把 Key，放在一起省得来回找；
              //   ③ 第三方渠道 —— 凭据类，装完基本不碰，压到功能配置之后；
              //   ④ 数据 / 支持 / 关于 —— 偶尔为之，留在最下面。
              // 每一节内部也遵循同一条：先看后改（摘要、说明），再给控件。
              _Section(
                title: l10n.settingsAppearance,
                subtitle: l10n.settingsAppearanceDesc,
                children: [
                  Text(l10n.settingsTheme,
                      style: const TextStyle(fontSize: 14)),
                  const SizedBox(height: 8),
                  _ThemePicker(
                    value: themeId,
                    onChanged: (id) async {
                      await saveSetting(ref, 'app_theme', id);
                      if (mounted) setState(() {});
                    },
                  ),
                  const SizedBox(height: 14),
                  Text(l10n.settingsBrightness,
                      style: const TextStyle(fontSize: 14)),
                  const SizedBox(height: 8),
                  SegmentedButton<AppBrightness>(
                    segments: [
                      for (final b in AppBrightness.values)
                        ButtonSegment(
                          value: b,
                          label: Text(b.label),
                          icon: Icon(b.icon, size: 16),
                        ),
                    ],
                    selected: {brightness},
                    showSelectedIcon: false,
                    onSelectionChanged: (s) async {
                      await saveSetting(ref, 'app_brightness', s.first.id);
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),

              /* ---------------------- 语言 ---------------------- */
              _Section(
                title: l10n.settingsLanguage,
                subtitle: l10n.settingsLanguageDesc,
                children: [
                  // 选项从 supportedLocales 动态生成：将来往 l10n/ 里放一个
                  // app_de.arb，德语就自动出现在这里，无需改本页代码。
                  //
                  // 原来这里是 6 行 RadioListTile（跟随系统 + 5 种语言），
                  // 光这一个设置就吃掉大半屏，而它恰恰是「装完基本只调一次」
                  // 的那一类。收成下拉：一行占位，点开才展开。
                  DropdownButtonFormField<String?>(
                    value: locale?.languageCode,
                    isDense: true,
                    isExpanded: true,
                    // 不给 label：卡片标题就是「界面语言」，再挂一个同名
                    // floating label 纯属重复，还多占一行高度。
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(l10n.settingsLanguageSystem,
                            overflow: TextOverflow.ellipsis),
                      ),
                      for (final l in S.supportedLocales)
                        DropdownMenuItem<String?>(
                          value: l.languageCode,
                          child: Text(languageName(l.languageCode),
                              overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) async {
                      // 空串 = 跟随系统，与老数据里 app_locale 的写法一致
                      await saveSetting(ref, 'app_locale', v ?? '');
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),

              /* ---------------------- 分类 ---------------------- */
              // 放在语言后面：两者都是「这套 App 怎么称呼你的书」的层面，
              // 比 API Key 之类的一次性配置更靠近日常使用。
              _Section(
                title: appLoc.s_4b2c9e58,
                subtitle: appLoc.s_8d3f6a12,
                children: const [_CategoryManager()],
              ),

              _Section(
                title: appLoc.s_75bf6943,
                subtitle: appLoc.s_9e8f6691,
                children: [
                  // 协议选择放在最前面：它决定后面 Base URL 和请求体的形状，
                  // 先选协议再填地址，比填完发现不对再回头改要省事
                  SegmentedButton<LlmProtocol>(
                    segments:  [
                      ButtonSegment(
                        value: LlmProtocol.openai,
                        label: Text(appLoc.s_2ad3b6ba),
                        icon: Icon(Icons.memory, size: 16),
                      ),
                      ButtonSegment(
                        value: LlmProtocol.anthropic,
                        label: Text('Claude'),
                        icon: Icon(Icons.auto_awesome, size: 16),
                      ),
                    ],
                    selected: {_protocol},
                    showSelectedIcon: false,
                    onSelectionChanged: (s) {
                      setState(() {
                        _protocol = s.first;
                        _wereadOk = null;
                        _wereadText = null;
                        _llmOk = null;
                        _llmText = null;
                      });
                      _save();
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(_protocol.hint,
                      style: const TextStyle(fontSize: 11, color: Colors.grey)),
                  const SizedBox(height: 12),

                  // 预设收成一个下拉：ActionChip 铺一排又长又乱，
                  // 下拉点开才展开，选完自动收起，也顺手把 Base URL / 模型填好。
                  DropdownButtonFormField<LlmPreset>(
                    value: null,
                    isDense: true,
                    decoration:  InputDecoration(
                      labelText: appLoc.s_cc3c9556,
                      hintText: appLoc.s_9021b9f9,
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final p in presets)
                        DropdownMenuItem(value: p, child: Text(p.name)),
                    ],
                    // 值恒为 null：选一次即应用，再点开还是完整列表
                    onChanged: (p) {
                      if (p != null) _applyPreset(p);
                    },
                  ),
                  const SizedBox(height: 12),

                  TextField(
                    controller: _llmBase,
                    onChanged: (_) => _scheduleSave(),
                    decoration: const InputDecoration(
                      labelText: 'Base URL',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _llmKey,
                    obscureText: _obscure,
                    onChanged: (_) => _scheduleSave(),
                    decoration: InputDecoration(
                      labelText: 'API Key',
                      hintText: _protocol == LlmProtocol.anthropic
                          ? 'sk-ant-xxxxxxxx'
                          : 'sk-xxxxxxxx',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _llmModel,
                    onChanged: (_) => _scheduleSave(),
                    decoration:  InputDecoration(
                      labelText: appLoc.s_1fd51aaa,
                      helperText: appLoc.s_209e1f28,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _busy != null ? null : _pullModels,
                        icon: const Icon(Icons.cloud_download_outlined, size: 18),
                        label:  Text(appLoc.s_ab135d7c),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _busy != null ? null : _testLlm,
                        icon: const Icon(Icons.bolt_outlined, size: 18),
                        label:  Text(appLoc.s_a46a5664),
                      ),
                      OutlinedButton(
                        onPressed: () => setState(() => _obscure = !_obscure),
                        child: Text(_obscure ? appLoc.s_e4f7e107 : appLoc.s_b13be56e),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                   Text(
                    appLoc.s_9ac01f6b,
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),

                  if (_llmText != null) ...[
                    const SizedBox(height: 10),
                    _ResultBanner(ok: _llmOk, text: _llmText!),
                  ],
                ],
              ),

              _Section(
                title: appLoc.s_0001747c,
                subtitle: appLoc.s_3f5cbdbf,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: imageLlmConsent,
                    onChanged: (v) async {
                      await saveSetting(ref, 'image_llm_consent', '$v');
                      if (mounted) setState(() {});
                    },
                    title:  Text(appLoc.s_590c78f3, style: TextStyle(fontSize: 14)),
                    subtitle:  Text(
                      appLoc.s_8de14f3e,
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: ocrEnhance,
                    onChanged: (v) async {
                      await saveSetting(ref, 'ocr_enhance', '$v');
                      if (mounted) setState(() {});
                    },
                    title:  Text(appLoc.s_9130a4ed, style: TextStyle(fontSize: 14)),
                    subtitle:  Text(
                      appLoc.s_b79fc99c,
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),

              /* ------------------- 第三方渠道（高级） ------------------- */
              // 从「设置第一屏的微信读书专属 Key」降级成通用渠道分组：
              //  1) 不同平台的对接方式千差万别（微信读书走官方 Skill 网关，
              //     国际平台多靠 CSV 导出），把它们塞进同一个「Key 输入框」
              //     的模型本身就是错的；
              //  2) 首位放一个国内平台，对国际用户是噪音。
              // 导入页仍是这些渠道的实际使用入口，这里只负责凭据。
              _Section(
                title: l10n.settingsChannels,
                subtitle: l10n.settingsChannelsDesc,
                children: [
                  TextField(
                    controller: _wereadKey,
                    obscureText: _obscure,
                    onChanged: (_) => _scheduleSave(),
                    decoration: const InputDecoration(
                      labelText: 'WeRead API Key',
                      hintText: 'wrk-xxxxxxxx',
                      helperText:
                          '在微信读书 App「我 → 设置 → 微信读书 Skill」获取',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy != null ? null : _testWeread,
                    icon: const Icon(Icons.wifi_tethering, size: 18),
                    label:  Text(appLoc.s_e44e9f26),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(Icons.add_circle_outline,
                          size: 15,
                          color: Theme.of(context).colorScheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l10n.settingsChannelAddHint,
                          style: TextStyle(
                              fontSize: 11,
                              color:
                                  Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                  if (_wereadText != null) ...[
                    const SizedBox(height: 10),
                    _ResultBanner(ok: _wereadOk, text: _wereadText!),
                  ],

                  // ── 搜索服务 ────────────────────────────────────────
                  //
                  // 推荐书单第 4 档「联网搜索」要用。
                  //
                  // 做成**可配置**而不是写死一家：搜索 API 的订阅与配额
                  // 各家不同，写死等于「没订那家这一档直接废掉」。
                  // 默认 endpoint 指向 Bing Web Search v7，填别的地址
                  // 就能换成任何兼容服务。
                  const SizedBox(height: 14),
                  Divider(height: 1),
                  const SizedBox(height: 14),
                  Text(
                    appLoc.settingsSearchService,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _searchKey,
                    obscureText: _obscure,
                    onChanged: (_) => _scheduleSave(),
                    decoration: InputDecoration(
                      labelText: appLoc.settingsSearchKeyLabel,
                      hintText: 'sk-xxxxxxxx',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _searchEndpoint,
                    onChanged: (_) => _scheduleSave(),
                    decoration: InputDecoration(
                      labelText: appLoc.settingsSearchEndpointLabel,
                      hintText: SearchClient.defaultEndpoint,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _searchHeaders,
                    onChanged: (_) => _scheduleSave(),
                    decoration: InputDecoration(
                      labelText: appLoc.settingsSearchHeadersLabel,
                      hintText: '{"X-Custom": "value"}',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy != null ? null : _testSearch,
                    icon: const Icon(Icons.wifi_tethering, size: 18),
                    label: Text(appLoc.s_e44e9f26),
                  ),
                  if (_searchText != null) ...[
                    const SizedBox(height: 10),
                    _ResultBanner(ok: _searchOk, text: _searchText!),
                  ],
                ],
              ),

              // ── 阅读提醒 ────────────────────────────────────────────
              //
              // 放在「第三方渠道」之后、「数据」之前：提醒属于「App 怎么替我
              // 做一件事」这一组功能设置，不是数据也不是关于。
              //
              // 这一段存在的唯一理由：用户报「提醒只在打开 App 时才有」。
              // 而这个现象的成因**全在系统侧**（通知权限 / 渠道被关 /
              // 国产 ROM 清后台），App 里看不出来，用户也不知道该改哪里。
              // 面板把三件事如实摆出来，并给出去系统设置改的入口——
              // 诊断不了就修不了，而修不了就只能反复问「你用的什么手机」。
              // 提醒体检面板是 Android/iOS 专属：flutter_local_notifications
              // 没有 Windows 实现，桌面端本地通知尚不支持（规划中），
              // 摆一个永远「不可用」的面板只会让用户困惑，桌面端直接隐藏。
              if (AppPaths.isMobile)
                _Section(
                  title: l10n.settingsPlanReminder,
                  subtitle: l10n.reminderDiagDesc,
                  children: [
                    _ReminderPanel(
                      diag: _remindDiag,
                      onOpenNotifications: () async {
                        await SystemSettings.openNotificationSettings();
                      },
                      onOpenBackground: () async {
                        await SystemSettings.openBatteryOptimizationSettings();
                      },
                      onOpenAutoStart: () async {
                        await SystemSettings.openAutoStartSettings();
                      },
                    ),
                  ],
                ),

              // 桌面端数据目录：活库在 Support 目录、备份在
              // Documents/Readnest/backups/，给用户一个能直接打开
              // 两个目录的入口（找备份文件、迁移数据时用得上）。
              if (AppPaths.isDesktop)
                _Section(
                  title: l10n.desktopDataTitle,
                  subtitle: l10n.desktopDataDesc,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () async {
                            final dir = await AppPaths.backupDirectory();
                            await _openFolder(dir.path);
                          },
                          icon: const Icon(Icons.folder_open_outlined, size: 18),
                          label: Text(l10n.desktopOpenBackupDir),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final path =
                                await AppPaths.databaseFilePath('reading_tracker.db');
                            await _openFolder(File(path).parent.path);
                          },
                          icon: const Icon(Icons.storage_outlined, size: 18),
                          label: Text(l10n.desktopOpenDataDir),
                        ),
                      ],
                    ),
                  ],
                ),

              _Section(
                title: appLoc.s_67677b3d,
                subtitle: appLoc.s_d596ba9b,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const BackupPage()),
                    ),
                    icon: const Icon(Icons.ios_share_outlined),
                    label:  Text(appLoc.s_39239742),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: autoShelveEnabled,
                    onChanged: (v) async {
                      await saveSetting(ref, AutoShelve.enabledKey, '$v');
                    },
                    title: Text(appLoc.autoShelveTitle,
                        style: const TextStyle(fontSize: 14)),
                    subtitle: Text(
                      appLoc.autoShelveSubtitle,
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: autoBackupEnabledAB,
                    onChanged: (v) async {
                      await saveSetting(ref, AutoBackup.enabledKey, '$v');
                    },
                    title: Text(appLoc.autoBackupTitle,
                        style: const TextStyle(fontSize: 14)),
                    subtitle: Text(
                      appLoc.autoBackupSubtitle,
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                  if (autoBackupEnabledAB) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(appLoc.autoBackupInterval,
                              style: const TextStyle(fontSize: 13)),
                        ),
                        DropdownButton<int>(
                          value: autoBackupIntervalAB,
                          items: AutoBackup.intervalPresets.keys
                              .map((d) => DropdownMenuItem(
                                    value: d,
                                    child: Text(_intervalLabel(d)),
                                  ))
                              .toList(),
                          onChanged: (v) async {
                            if (v == null) return;
                            await saveSetting(
                                ref, AutoBackup.intervalKey, '$v');
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _lastBackupDisplay == null
                                ? appLoc.autoBackupNever
                                : appLoc.autoBackupLast(time: _lastBackupDisplay!),
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _backupBusy ? null : _backupNow,
                          icon: _backupBusy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.backup_outlined, size: 18),
                          label: Text(appLoc.autoBackupNow),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      appLoc.autoBackupKeepNote(
                          count: AutoBackup.keepCount),
                      style: const TextStyle(fontSize: 11),
                    ),
                    if (_backupNote != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: _backupOk
                              ? Theme.of(context)
                                  .colorScheme
                                  .primaryContainer
                              : Theme.of(context)
                                  .colorScheme
                                  .errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: SelectableText(
                          _backupNote!,
                          style: TextStyle(
                            fontSize: 12,
                            color: _backupOk
                                ? Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer
                                : Theme.of(context)
                                    .colorScheme
                                    .onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ],
                ],
              ),

              _Section(
                title: l10n.supportDev,
                subtitle: l10n.supportDevDesc,
                children: [
                  // 打赏入口内置两个：国内（爱发电）+ 国外（Ko-fi）。
                  // 国内链接留空则不显示，便于没有国内渠道时只保留 Ko-fi。
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      if (AppInfo.tipUrlDomestic.isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: () => _openExternal(AppInfo.tipUrlDomestic),
                          icon: const Icon(Icons.favorite_outline, size: 18),
                          label: Text(l10n.openTipDomestic),
                        ),
                      OutlinedButton.icon(
                        onPressed: () => _openExternal(AppInfo.tipUrl),
                        icon: const Icon(Icons.favorite_border, size: 18),
                        label: Text(l10n.openTipForeign),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    AppInfo.tipUrlDomestic.isNotEmpty
                        ? '${AppInfo.tipUrlDomestic}\n${AppInfo.tipUrl}'
                        : AppInfo.tipUrl,
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
              ),

              // ── 检查更新 ────────────────────────────────────────────
              //
              // 只**告诉**用户有新版本，不自动下载、不自动安装：
              // 阅读类App 静默下载安装包既费流量又越过用户选择，
              // 而且应用数据在本地，覆盖安装前用户可能想先看一眼
              // 更新说明再决定。更新说明必须**先展示、后给下载入口**。
              _Section(
                title: l10n.checkUpdate,
                subtitle: l10n.checkUpdateDesc,
                children: [
                  OutlinedButton.icon(
                    onPressed: _checkingUpdate ? null : _checkUpdate,
                    icon: _checkingUpdate
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.system_update_alt, size: 18),
                    label: Text(_checkingUpdate
                        ? l10n.checkingForUpdate
                        : l10n.checkUpdate),
                  ),
                ],
              ),

              _Section(
                title: l10n.about,
                subtitle: l10n.aboutDesc,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      // 应用介绍页：它是这一块里唯一「介绍这个应用本身」的链接。
                      // 按界面语言选介绍页：中文页与英文页是两份独立页面，
                      // 这里直接给对的那一份，不让英文用户先落在一屏中文上。
                      OutlinedButton.icon(
                        onPressed: () => _openExternal(
                          Localizations.localeOf(context).languageCode == 'zh'
                              ? AppInfo.appPage
                              : AppInfo.appPageEn,
                        ),
                        icon: const Icon(Icons.menu_book_outlined, size: 18),
                        label: Text(l10n.appIntroPage),
                      ),
                      OutlinedButton.icon(
                        // 中文设备看中文版政策，其余看英文版；
                        // 两个地址都由 store/web/ 生成，与商店后台填写的一致。
                        onPressed: () => _openExternal(
                          AppInfo.privacyPolicyFor(Localizations.localeOf(context)),
                        ),
                        icon: const Icon(Icons.privacy_tip_outlined, size: 18),
                        label: Text(l10n.privacyPolicy),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '${AppInfo.name} · '
                    '${l10n.appVersionLabel(version: AppInfo.versionLabel)}',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),

              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.check_circle_outline, size: 15, color: cs.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      appLoc.s_3c21597a,
                      style: TextStyle(fontSize: 12, color: cs.primary),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 24),
               Text(
                appLoc.s_68885a92,
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          if (_busy != null)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black38,
                child: Center(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 12),
                          Text(_busy!),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 测试结果条。消息里常带换行（错误提示 + 处理建议），所以用多行文本。
/// 「检查更新」弹窗的三种结果：失败 / 已是最新 / 有新版。
///
/// ## 为什么要抽成数据而不是三个独立方法
///
/// 三种结果的**弹窗外壳完全一样**（标题 + 可滚动正文 + 取消/主按钮），
/// 差别只在标题、正文段落、主按钮指向哪个地址。写成三个方法就会有三份
/// 几乎相同的 `showDialog`，以后要调内边距、加标题图标、
/// 处理窄屏高度时得改三处—— 那种重复迟早会漏改一处。
///
/// 正文用**函数**而不是已渲染的 `Widget` 列表：因为文案要在
/// `showDialog` 的 builder 里、拿到该 locale 的 [S] 之后才能取。
/// 在数据类里就构建 Widget 会强迫它持有 context，
/// 那正是这个类要避免的（S 是全局单例 [appLoc]，不需要 context）。
class _UpdateDialogData {
  const _UpdateDialogData._({
    required this.title,
    required this.body,
    required this.actionUrl,
    required this.actionLabel,
    this.failureKind,
  });

  /// 检查失败。失败要说清是哪一类，用户才知道该重试还是等网络。
  factory _UpdateDialogData.failed(UpdateCheckError kind) =>
      _UpdateDialogData._(
        title: (l10n) => l10n.updateCheckFailed,
        body: (l10n) => [Text(updateErrorText(kind))],
        actionUrl: null,
        actionLabel: (l10n) => '',
        failureKind: kind,
      );

  /// 已经是最新版。没有下载入口——给了也只会是当前版本。
  factory _UpdateDialogData.upToDate(UpdateInfo info) => _UpdateDialogData._(
        title: (l10n) => l10n.updateUpToDate,
        body: (l10n) => [
          Text(l10n.updateUpToDateDesc(version: info.currentVersion)),
        ],
        actionUrl: null,
        actionLabel: (l10n) => '',
      );

  /// 有新版。主按钮指向 APK 直链；拿不到直链就退回发布页，
  /// 不能变成「知道有新版却没有任何下一步」。
  factory _UpdateDialogData.available(UpdateInfo info) {
    final url = info.downloadUrl ?? _releasePageUrl;
    return _UpdateDialogData._(
      title: (l10n) => l10n.updateAvailable(version: info.latestVersion),
      body: (l10n) => [
        Text(l10n.updateAvailableDesc(
            current: info.currentVersion, latest: info.latestVersion)),
        if (info.publishedAt != null) ...[
          const SizedBox(height: 6),
          Text(
            l10n.updateReleasedOn(date: _formatDate(info.publishedAt!)),
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
        const SizedBox(height: 14),
        Text(l10n.updateNotesTitle,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        ..._releaseNoteWidgets(info.releaseNotes, l10n),
        if (info.downloadUrl == null) ...[
          const SizedBox(height: 10),
          Text(l10n.updateNeverInstalled(version: info.latestVersion),
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
        ],
      ],
      actionUrl: url,
      actionLabel: (l10n) => info.downloadUrl != null
          ? l10n.updateDownload(version: info.latestVersion)
          : l10n.updateOpenRelease,
    );
  }

  /// Release 找不到 APK 时的兜底地址。用户至少能自己找到安装包。
  static final Uri _releasePageUrl =
      Uri.parse('${AppInfo.homepage}readnest/');

  final String Function(S l10n) title;
  final List<Widget> Function(S l10n) body;
  final Uri? actionUrl;
  final String Function(S l10n) actionLabel;
  final UpdateCheckError? failureKind;

  /// 失败时在弹窗关闭后补一条 SnackBar。
  ///
  /// 为什么不只靠弹窗：弹窗要用户点「好」才消失，
  /// 而「检查失败」这种信息应该在用户关掉后仍然留一条痕迹。
  bool get showFailureSnackBar => failureKind != null;
}

/// 把更新说明压成段落 Widget 列表。
///
/// 空说明给一句占位，而不是显示空白区——空白会让人以为界面坏了。
List<Widget> _releaseNoteWidgets(String notes, S l10n) {
  final lines = notes
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (lines.isEmpty) {
    return [
      Text(l10n.updateNoNotes,
          style: const TextStyle(fontSize: 12, color: Colors.grey)),
    ];
  }
  return [
    for (final line in lines)
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text('· ${_stripBullet(line)}', style: const TextStyle(height: 1.5)),
      ),
  ];
}

/// 去掉 [UpdateChecker] 加上的 `- ` 前缀，弹窗里用圆点排版。
String _stripBullet(String line) =>
    line.startsWith('- ') ? line.substring(2) : line;

/// `2026-10-09 17:23` 形态的本地时间。
///
/// 刻意不引入 `intl`：这里的格式是固定的，
/// 而 `intl` 的本地化日期格式需要 `initializeDateFormatting`，
/// 为了一个日期串给整个应用加一条初始化依赖不划算。
String _formatDate(DateTime dt) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
      '${two(dt.hour)}:${two(dt.minute)}';
}

class _ResultBanner extends StatelessWidget {
  final bool? ok;
  final String text;

  const _ResultBanner({required this.ok, required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final good = ok == true;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: good ? cs.primaryContainer : cs.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(good ? Icons.check_circle_outline : Icons.error_outline,
              size: 18, color: good ? cs.onPrimaryContainer : cs.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                color: good ? cs.onPrimaryContainer : cs.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 用系统文件管理器打开一个目录（桌面端）。
///
/// 不走 url_launcher：file:// URI 在 Windows 上行为不稳定；
/// 直接调各平台的文件管理器命令最可靠。失败静默——打不开目录
/// 不是错误，用户还能按设置页说明自己找。
Future<void> _openFolder(String path) async {
  try {
    if (Platform.isWindows) {
      await Process.start('explorer.exe', [path]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [path]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [path]);
    }
  } catch (_) {
    // 静默降级
  }
}

class _Section extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<Widget> children;

  const _Section({required this.title, required this.subtitle, required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(subtitle, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// 提醒体检面板。
///
/// 每一行对应「提醒送不到」的一个成因：
///  1. 通知权限没给（Android 13+ 的 POST_NOTIFICATIONS）；
///  2. 通知渠道被用户关掉；
///  3. 系统在后台掐掉本 App（国产 ROM 的省电策略 / 自启动）；
///  4. 提醒压根没排上（AlarmManager 里的排期被清掉）。
///
/// 之所以要在设置里显式摆出来：这些状态**在 App 里完全看不出来**，
/// 用户唯一能观察到的是「没收到通知」这一个结果。
/// 不给入口，用户就只能一直问「是不是 App 的 bug」。
class _ReminderPanel extends StatelessWidget {
  final ReminderDiagnostics? diag;
  final Future<void> Function() onOpenNotifications;
  final Future<void> Function() onOpenBackground;
  final Future<void> Function() onOpenAutoStart;

  const _ReminderPanel({
    required this.diag,
    required this.onOpenNotifications,
    required this.onOpenBackground,
    required this.onOpenAutoStart,
  });

  /// 有「自启动」概念的国产 ROM。只有这些机型才需要给出自启动入口——
  /// 原生 AOSP 上给这个按钮是纯噪音。
  static const _autoStartBrands = {
    'miui',
    'coloros',
    'emui',
    'harmony',
    'originos',
    'iqoo',
    'oneplus',
  };

  @override
  Widget build(BuildContext context) {
    final d = diag;
    if (d == null) {
      return const SizedBox(
        height: 20,
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    final cs = Theme.of(context).colorScheme;
    final needsAutoStart = _autoStartBrands.contains(d.romBrand);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ReminderRow(
          icon: Icons.notifications_active_outlined,
          ok: d.notificationsAllowed,
          okText: appLoc.reminderNotifOn,
          badText: appLoc.reminderNotifOff,
          action: d.notificationsAllowed
              ? null
              : _ReminderRow.button(
                  label: appLoc.reminderNotifBtn,
                  onPressed: onOpenNotifications,
                ),
        ),
        const SizedBox(height: 8),
        _ReminderRow(
          icon: Icons.battery_saver_outlined,
          ok: !d.backgroundRestricted,
          okText: appLoc.reminderBgOk,
          badText: appLoc.reminderBgBlocked,
          action: d.backgroundRestricted
              ? _ReminderRow.button(
                  label: appLoc.reminderBgBtn,
                  onPressed: onOpenBackground,
                )
              : null,
        ),
        if (needsAutoStart) ...[
          const SizedBox(height: 8),
          _ReminderRow(
            icon: Icons.restart_alt,
            ok: false,
            okText: '',
            badText: appLoc.reminderAutoStartHint,
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => onOpenAutoStart(),
              icon: const Icon(Icons.rocket_launch_outlined, size: 16),
              label: Text(appLoc.reminderAutoStartBtn),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Text(
          appLoc.reminderScheduledCount(count: d.scheduledCount),
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// 体检面板里的一行：图标 + 状态 + 可选的动作。
class _ReminderRow extends StatelessWidget {
  final IconData icon;
  final bool ok;
  final String okText;
  final String badText;
  final Widget? action;

  const _ReminderRow({
    required this.icon,
    required this.ok,
    required this.okText,
    required this.badText,
    this.action,
  });

  /// 造一个动作按钮。抽成静态方法是因为构造时不好直接写闭包。
  static Widget button({
    required String label,
    required Future<void> Function() onPressed,
  }) =>
      TextButton(
        onPressed: () => onPressed(),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12)),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = ok ? cs.primary : cs.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            ok ? okText : badText,
            style: TextStyle(fontSize: 12, color: ok ? cs.onSurface : cs.error),
          ),
        ),
        if (action != null) action!,
      ],
    );
  }
}

/// 皮肤选择器：一个预览块 + 一个下拉。
///
/// ## 为什么不是一排色块
///
/// 早期版本把 5 套皮肤铺成 5 个圆形色块。皮肤加到 10 套之后这条路走不通：
/// 46px 的色块要占两行、占掉设置页里最贵的一块竖向空间，而且
/// **看不出差别**——所有色块都只填种子色，而一套皮肤的气质大半在
/// **纸色**上（见[AppTheme.paperTint]），不填纸色的色块等于
/// 10 个几乎一样的圆点。
///
/// 现在改成「左边看、右边选」：预览块显示这套皮肤的**真实纸色与主色**
/// （就是界面上真正会出现的那个配色），右边一个下拉列出全部皮肤名。
/// 用户在下拉里读名字、在预览块里看效果，与设置页其他长选项的交互一致。
/// 皮肤选择器：预览块 + 下拉。
///
/// 为什么是「预览块 + 下拉」而不是一排色块：12 套皮肤铺成色块要占两三行，
/// 而皮肤是「装完基本只调一次」的设置（约定：选项超过 4 个就收成下拉）。
///
/// 下拉里按 **纯色 / 贴图** 分组：这个区分对用户是实质性的——
/// 纯色皮肤换了不起眼，贴图皮肤一眼就变，列在一起时需要标签才分得清。
class _ThemePicker extends StatelessWidget {
  final String value;
  final ValueChanged<String> onChanged;

  const _ThemePicker({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.byId(value);

    return Row(
      children: [
        _SkinPreview(theme: theme, size: 52),
        const SizedBox(width: 14),
        Expanded(
          child: DropdownButtonFormField<String>(
            // ⚠️ Flutter 3.24 是 `value`，`initialValue` 要 3.35+ 才有。
            value: theme.id,
            isExpanded: true,
            decoration: const InputDecoration(),
            items: [
              for (final group in [
                (label: null, themes: appThemes.where((t) => !t.hasBackground)),
                (label: appLoc.s_2f8a1c47, themes: appThemes.where((t) => t.hasBackground)),
              ])
                ..._dropdownGroup(context, group.label, group.themes.toList()),
            ],
            onChanged: (id) {
              if (id != null && id != value) onChanged(id);
            },
          ),
        ),
      ],
    );
  }

  /// 一个分组标题 + 组内各皮肤项。
  List<DropdownMenuItem<String>> _dropdownGroup(
      BuildContext context, String? label, List<AppTheme> themes) {
    return [
      if (label != null)
        DropdownMenuItem<String>(
          enabled: false,
          child: Text(label,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              )),
        ),
      for (final t in themes)
        DropdownMenuItem<String>(
          value: t.id,
          child: Row(
            children: [
              // 缩略图：贴图皮肤显示真实图片，纯色显示主色点。
              // 尺寸压到 20px —— 下拉项高只有 24px 左右，再大就挤。
              _SkinPreview(theme: t, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(t.label, overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
        ),
    ];
  }
}

/// 单个皮肤的预览块。
///
/// 贴图皮肤要显示**真实图片**而不是主色块：贴图是这套皮肤的辨识度所在，
/// 只给个主色圆点，用户在设置页根本判断不出换了这套会变成什么样。
/// 每项都解码一张 540x810 的图会拖慢下拉展开，所以只在
/// opacity 低到几乎看不见时才退回色点。
class _SkinPreview extends StatelessWidget {
  const _SkinPreview({required this.theme, required this.size});

  final AppTheme theme;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = buildTheme(theme, Brightness.light).colorScheme;
    final asset = theme.backgroundAsset;

    final inner = asset != null
        ? ClipRRect(
            borderRadius: BorderRadius.circular(size * 0.22),
            child: Image.asset(
              asset,
              width: size,
              height: size,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
              errorBuilder: (_, __, ___) =>
                  ColoredBox(color: scheme.primary, child: const SizedBox()),
            ),
          )
        : DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(size * 0.22),
            ),
            child: Center(
              child: Text(
                theme.label.isEmpty ? '?' : theme.label.characters.first,
                style: TextStyle(
                  color: scheme.onPrimary,
                  fontSize: size * 0.42,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          );

    // 外圈露一圈真实纸色，让「这套皮肤的底色」也能被看到 ——
    // 纸色是从种子色相派生的，光看主色圆点判断不出来。
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surface,
        shape: BoxShape.circle,
        border: Border.all(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: 1,
        ),
      ),
      padding: EdgeInsets.all(size * 0.12),
      child: ClipOval(child: inner),
    );
  }
}

/// 分类词表管理：改名 / 删除 / 新增 / 恢复默认。
///
/// 独立成一个 Widget 而不是塞进设置页的 build：它要维护输入框、
/// 要弹确认框、要写两张 settings 表，混进那个上千行的 build 里
/// 会让任何一处改动都要在长方法里翻找。
class _CategoryManager extends ConsumerStatefulWidget {
  const _CategoryManager();

  @override
  ConsumerState<_CategoryManager> createState() => _CategoryManagerState();
}

class _CategoryManagerState extends ConsumerState<_CategoryManager> {
  final _ctrl = TextEditingController();

  /// 下拉里当前选中的分类；「改名 / 删除」都作用于它。
  ///
  /// 默认分类就有二十来个，逐行铺开能把整页设置撑到三屏，而分类管理
  /// 本身是低频操作——绝大多数人一辈子只改两三个词条。所以改成
  /// 「下拉选一个 → 对它做操作」，词表整体收进下拉里。
  String? _picked;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// 词表改动落盘。
  ///
  /// 两个名单一起写：只写一个会出现「新增了 A、却还隐藏着 B」的半截状态。
  Future<void> _persist() async {
    await saveSetting(ref, kCustomCategoriesKey,
        encodeCategoryList(categoryVocabulary.custom));
    await saveSetting(
        ref, kHiddenCategoriesKey, encodeCategoryList(categoryVocabulary.hidden));
    if (mounted) setState(() {});
  }

  Future<void> _add() async {
    final name = _ctrl.text.trim();
    if (name.isEmpty) {
      _snack(appLoc.s_9f4e7a35);
      return;
    }
    if (!addCategory(name)) {
      _snack(appLoc.s_7a2d6c81);
      return;
    }
    _ctrl.clear();
    await _persist();
    _snack(appLoc.s_5e9c1b47(name: name));
  }

  /// 重命名：先改词表，再把存量书迁移到新名字。
  ///
  /// 顺序不能反——先迁书的话，万一词表写入失败，库里就躺着一个
  /// 没有任何分类会承认它的值。
  Future<void> _rename(String old) async {
    final ctrl = TextEditingController(text: old);
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(appLoc.s_6a9e4c27),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: appLoc.s_2c8b5d09,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(appLoc.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(appLoc.s_fe93ef35),
          ),
        ],
      ),
    );
    if (next == null || next.isEmpty || next == old) return;
    if (categoryVocabulary.contains(next)) {
      _snack(appLoc.s_7a2d6c81);
      return;
    }
    renameCategory(old, next);
    final moved = await ref.read(repoProvider).recategorize(old, next);
    await _persist();
    // 旧名已经不在词表里，选中项要跟着走，否则下拉会断言 value 不在 items 中
    if (mounted) setState(() => _picked = next);
    _snack(appLoc.s_9d2e7f13(name: next, count: '$moved'));
  }

  /// 删除：先把书迁到「未分类」，再从词表里去掉。
  ///
  /// 确认框里带上受影响的数量。「删除『宗教』」和「删除『宗教』
  /// （12 本书会归入未分类）」是两个完全不同的决定——
  /// 用户有权在按下之前知道自己要动多少数据。
  Future<void> _delete(String name) async {
    final count = await ref.read(repoProvider).categoryCount(name);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(appLoc.s_8c4a1e92(name: name)),
        content: Text(appLoc.s_1d7b3f08(count: '$count')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(appLoc.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(appLoc.s_ecbd7449),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (count > 0) {
      await ref.read(repoProvider).recategorize(name, kUncategorized);
    }
    removeCategory(name);
    await _persist();
    if (mounted) setState(() => _picked = null);
    _snack(appLoc.s_3b7f2d64(name: name));
  }

  Future<void> _restore() async {
    restoreDefaultCategories();
    await _persist();
    _snack(appLoc.s_4e1c7a69);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10nPick = S.of(context).settingsCategoryPick;
    final l10nEmpty = S.of(context).settingsCategoryEmpty;
    final active = categoryVocabulary.active;
    // 每次 build 都校准一次选中项：改名 / 删除之后旧名已经不在词表里，
    // 而 DropdownButton 的 value 必须命中 items 中某一项，否则直接抛断言。
    // 词表非空时默认落在第一项，省掉一次无谓的点击。
    if (_picked != null && !active.contains(_picked)) _picked = null;
    if (_picked == null && active.isNotEmpty) _picked = active.first;
    final picked = _picked;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (active.isEmpty)
          Text(l10nEmpty,
              style: TextStyle(
                  fontSize: 12, color: theme.colorScheme.onSurfaceVariant))
        else ...[
          // 不用 ListView：外面已经是可滚动的设置页，嵌套可滚动组件
          // 会让这一块的高度算不出来（shrinkWrap 在这里也不解决问题）。
          DropdownButtonFormField<String>(
            value: picked,
            isDense: true,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: l10nPick,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            items: [
              for (final c in active)
                DropdownMenuItem(
                  value: c,
                  child: Row(
                    children: [
                      Flexible(
                          child: Text(categoryLabel(c),
                              overflow: TextOverflow.ellipsis)),
                      if (categoryVocabulary.isCustom(c)) ...[
                        const SizedBox(width: 6),
                        Text(appLoc.s_9c3f5d21,
                            style: TextStyle(
                                fontSize: 10,
                                color: theme.colorScheme.onSurfaceVariant)),
                      ],
                    ],
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _picked = v),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: picked == null ? null : () => _rename(picked),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: Text(appLoc.s_6a9e4c27),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: picked == null ? null : () => _delete(picked),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(appLoc.s_ecbd7449),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _ctrl,
                decoration: InputDecoration(
                  labelText: appLoc.s_2c8b5d09,
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _add(),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: _add,
              child: Text(appLoc.s_a1d885c1),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: categoryVocabulary.isEmpty ? null : _restore,
            child: Text(appLoc.s_2f5d8b13),
          ),
        ),
      ],
    );
  }
}

