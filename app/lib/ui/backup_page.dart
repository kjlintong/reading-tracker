import 'dart:convert';
import '../l10n/app_loc.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/backup.dart';
import '../services/app_paths.dart';
import '../providers.dart';

/// 数据导出与恢复。
///
/// 一键导出是**跨平台迁移**的唯一保障：换手机、换系统、App 重装，
/// 没有它就只能从头再导一遍书。所以导出的一定是整库快照
/// （books / reading_logs / notes / reading_plans / llm_reports / settings），
/// 不是「能看的一份报表」。
///
/// 用系统另存为对话框（SAF / NSSavePanel）而不是写死一个目录：
/// 写进 App 私有目录用户根本取不出来，等于没导出。
class BackupPage extends ConsumerStatefulWidget {
  const BackupPage({super.key});

  @override
  ConsumerState<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends ConsumerState<BackupPage> {
  bool _busy = false;
  String? _note;
  bool _noteOk = true;

  void _set(bool ok, String msg) => setState(() {
        _noteOk = ok;
        _note = msg;
      });

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final repo = ref.read(repoProvider);
      final data = await repo.dumpTables();
      final payload = BackupCodec.build(data: data, now: DateTime.now());
      final text = const JsonEncoder.withIndent('  ').convert(payload);
      final bytes = utf8.encode(text);

      final now = DateTime.now();
      final stamp = '${now.year}${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      final name = 'reading-tracker-$stamp.json';

      String? saved;
      try {
        saved = await FilePicker.platform.saveFile(
          dialogTitle: appLoc.s_66772db6,
          fileName: name,
          bytes: Uint8List.fromList(bytes),
        );
      } catch (_) {
        // 桌面端少数版本没实现 saveFile，退回备份目录，
        // 并把路径明确告诉用户——总比静默失败强
        final dir = await AppPaths.backupDirectory();
        final f = File(p.join(dir.path, name));
        await f.writeAsBytes(bytes);
        saved = f.path;
      }

      // 桌面端 file_picker 的 saveFile 历史上有「只返回路径、不写字节」
      // 的版本差异。拿到路径后核对一次：文件不存在或为空就自己补写，
      // 避免用户以为导出了、实际是个空壳。移动端 saveFile 返回的可能是
      // SAF 的 content:// 标识而不是真实路径，不能这么核对，只在桌面做。
      if (saved != null && AppPaths.isDesktop) {
        final f = File(saved);
        if (!await f.exists() || await f.length() == 0) {
          await f.writeAsBytes(bytes);
        }
      }

      if (saved == null) {
        _set(true, appLoc.s_6b198f0b);
        return;
      }
      final counts = {
        for (final e in data.entries) e.key: e.value.length,
      };
      _set(true, appLoc.s_a101fbdd(saved: saved, counts: _fmtCounts(counts)));
    } catch (e) {
      _set(false, appLoc.s_6ec2d38e(e: e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: appLoc.s_c699263b,
      type: FileType.custom,
      allowedExtensions: const ['json'],
      withData: true,
    );
    if (res == null || res.files.isEmpty) return;

    final path = res.files.first.path;
    String raw;
    try {
      // 优先用 withData 带回来的字节：Android 上 content:// 的 path
      // 可能是临时副本，直接 File(path) 读会拿到空文件
      final bytes = res.files.first.bytes;
      raw = bytes != null
          ? utf8.decode(bytes)
          : await File(path!).readAsString();
    } catch (e) {
      _set(false, appLoc.s_e34bdbcb(e: e));
      return;
    }

    final parsed = BackupCodec.parse(raw);
    if (parsed == null) {
      _set(false, appLoc.s_1dedeaa2);
      return;
    }
    if (parsed.data.isEmpty) {
      _set(false, appLoc.s_103c5811);
      return;
    }

    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title:  Text(appLoc.s_674a7957),
        content: Text(
          appLoc.s_94094e0d(length: _fmtCounts({for (final e in parsed.data.entries) e.key: e.value.length})),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child:  Text(appLoc.s_a0451c97)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child:  Text(appLoc.s_ec7085ab)),
        ],
      ),
    );
    if (ok != true) return;
    if (!mounted) return;

    setState(() => _busy = true);
    try {
      // 恢复是「清空再写回」，不可逆。动手前先把当前库导出一份
      // pre-restore 快照到 App 文档目录，误恢复时还能导回来。
      // 快照写失败就中止恢复——没有退路时不做破坏性操作。
      final repo = ref.read(repoProvider);
      final snapshotData = await repo.dumpTables();
      final snapshot = BackupCodec.build(data: snapshotData, now: DateTime.now());
      final dir = await AppPaths.backupDirectory();
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final stamp = '${now.year}${two(now.month)}${two(now.day)}'
          '-${two(now.hour)}${two(now.minute)}${two(now.second)}';
      final snapshotFile =
          File(p.join(dir.path, 'readnest-pre-restore-$stamp.json'));
      await snapshotFile.writeAsString(
          const JsonEncoder.withIndent('  ').convert(snapshot));

      final counts = await repo.restoreTables(parsed.data);
      // 恢复的数据里包含阅读计划，而计划的提醒是**排进系统闹钟**的，
      // 不会随数据库一起回来。恢复完必须重排一遍，
      // 否则用户导入备份后所有提醒都是死的（界面上还显示「已开启提醒」）。
      //
      // resetFirst: 恢复是整库覆盖，备份里删掉的计划不该留下孤儿闹钟——
      // 到了那个点照样弹提醒，而这条计划在备份里根本不存在。
      //
      // 放在 restoreTables 之后而不是之前：先落库再排期，
      // 排期读到的才是恢复进来的新计划。
      await resyncPlanReminders(ref, resetFirst: true);
      _set(true,
          '${appLoc.s_2296b134(first: parsed.exportedAt == null ? '' : appLoc.s_a537d6ac(first: parsed.exportedAt!.split('T').first), counts: _fmtCounts(counts))}\n\npre-restore snapshot: ${snapshotFile.path}');
    } catch (e) {
      _set(false, appLoc.s_e669bac1(e: e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fmtCounts(Map<String, int> c) => [
        if ((c['books'] ?? 0) > 0) appLoc.s_7c0be1cd(books: c['books']),
        if ((c['notes'] ?? 0) > 0) appLoc.s_dd2321ce(notes: c['notes']),
        if ((c['reading_logs'] ?? 0) > 0) appLoc.s_d48aa751(reading_logs: c['reading_logs']),
        if ((c['llm_reports'] ?? 0) > 0) appLoc.s_d044717e(llm_reports: c['llm_reports']),
        if ((c['settings'] ?? 0) > 0) appLoc.s_f4d248a7(settings: c['settings']),
      ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title:  Text(appLoc.s_8719bf89)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(appLoc.s_8fe27f12, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            appLoc.s_5d9af0a7,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : _export,
            icon: const Icon(Icons.ios_share_outlined),
            label:  Text(appLoc.s_582f4cb6),
          ),
          const SizedBox(height: 24),

          Text(appLoc.s_091ad5f4, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            appLoc.s_3a36f742,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: _busy ? null : _import,
            icon: const Icon(Icons.settings_backup_restore_outlined),
            label:  Text(appLoc.s_6f9ab88c),
          ),

          if (_busy) ...[
            const SizedBox(height: 20),
            const Center(child: CircularProgressIndicator()),
          ],
          if (_note != null) ...[
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _noteOk ? cs.primaryContainer : cs.errorContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                _note!,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: _noteOk ? cs.onPrimaryContainer : cs.onErrorContainer,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
