import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 平台路径适配器：数据库与备份文件该落在哪，一处说了算。
///
/// **为什么桌面端要分开**（Phase 0 Windows 审计结论）：
/// - Windows 上 `getApplicationDocumentsDirectory()` 指向用户可见的
///   `C:\Users\<user>\Documents\`，而且经常被 OneDrive 重定向同步。
///   把正在打开的 SQLite 活库放在那里：用户可能误删，OneDrive 同步
///   一个打开中的 `.db`（含 -wal/-shm）则有损坏风险。
///   所以桌面端活库改放 `getApplicationSupportDirectory()`
///   （Windows 上通常是 `%APPDATA%\<company>\<app>\`，不进同步范围）。
/// - 备份恰恰相反：它存在的意义就是「用户能找到、能拷走」，
///   所以桌面端备份放可见的 `Documents/Readnest/backups/`，
///   与活库物理分离。
/// - Android/iOS 保持原行为（文档目录），不惊动存量用户。
class AppPaths {
  const AppPaths._();

  /// 是否桌面平台（Windows / Linux / macOS）。
  ///
  /// 桌面专属分支（隐藏拍照入口、另存图片、NavigationRail 等）
  /// 统一用这个判断，不要在各处散写 `Platform.isWindows || ...`。
  static bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// 是否移动平台（Android / iOS），相机、相册、本地通知的可用范围。
  static bool get isMobile => Platform.isAndroid || Platform.isIOS;

  /// 活数据库文件的完整路径；桌面端会顺带做旧位置迁移。
  ///
  /// 迁移语义（只在桌面端、只发生一次）：
  /// - 新位置已有库 → 直接用，绝不覆盖；
  /// - 新位置没有、旧位置（Documents 根目录）有 → 复制过去
  ///   （连同 -wal/-shm），旧文件**保留不删**，当作一份兜底副本；
  /// - 两边都没有 → 全新安装，返回新路径由上层建库。
  static Future<String> databaseFilePath(String dbName) async {
    if (!isDesktop) {
      final dir = await getApplicationDocumentsDirectory();
      return p.join(dir.path, dbName);
    }
    final support = await getApplicationSupportDirectory();
    final newPath = p.join(support.path, dbName);
    final docs = await getApplicationDocumentsDirectory();
    final legacyPath = p.join(docs.path, dbName);
    await migrateLegacyDatabase(newPath: newPath, legacyPath: legacyPath);
    return newPath;
  }

  /// 把旧位置的数据库复制到新位置。返回是否真的发生了迁移。
  ///
  /// 复制而非移动：迁移中途断电/崩溃时旧库还在，不会两头落空；
  /// 先写临时文件再 rename，避免新位置出现半截文件被当成有效库打开。
  /// -wal 里可能有尚未 checkpoint 的已提交事务，必须跟主文件一起走，
  /// 否则迁移后会丢最近的写入。
  @visibleForTesting
  static Future<bool> migrateLegacyDatabase({
    required String newPath,
    required String legacyPath,
  }) async {
    if (newPath == legacyPath) return false;
    if (await File(newPath).exists()) return false;
    final legacy = File(legacyPath);
    if (!await legacy.exists()) return false;

    await Directory(p.dirname(newPath)).create(recursive: true);
    for (final suffix in const ['', '-wal', '-shm']) {
      final src = File('$legacyPath$suffix');
      if (!await src.exists()) continue;
      final tmp = File('$newPath$suffix.migrating');
      await src.copy(tmp.path);
      await tmp.rename('$newPath$suffix');
    }
    return true;
  }

  /// 备份文件目录（自动备份槽位、导出兜底、恢复前快照都落这里）。
  ///
  /// 桌面端：`Documents/Readnest/backups/`（可见、可拷走、与活库分离）。
  /// 移动端：应用文档目录（与 Phase 2 之前完全一致；Android 的自动备份
  /// 主路径仍走 MediaStore 写 Download，这里只是降级兜底）。
  static Future<Directory> backupDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    if (!isDesktop) return docs;
    final dir = Directory(p.join(docs.path, 'Readnest', 'backups'));
    await dir.create(recursive: true);
    return dir;
  }
}
