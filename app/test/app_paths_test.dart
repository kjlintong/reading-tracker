import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reading_tracker/services/app_paths.dart';

/// 桌面端数据库旧位置（Documents 根目录）→ 新位置（Support 目录）的迁移。
///
/// 这是 Phase 2 唯一动用户存量数据的逻辑：迁错了就是「升级后书架空了」，
/// 所以每条分支都要有断言——尤其是「新位置已有库时绝不覆盖」。
void main() {
  late Directory tmp;
  late String newPath;
  late String legacyPath;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('app_paths_test');
    newPath = p.join(tmp.path, 'support', 'reading_tracker.db');
    legacyPath = p.join(tmp.path, 'documents', 'reading_tracker.db');
    await Directory(p.dirname(legacyPath)).create(recursive: true);
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('旧库存在、新位置为空 → 复制迁移，旧文件保留', () async {
    await File(legacyPath).writeAsString('legacy-db');
    final migrated = await AppPaths.migrateLegacyDatabase(
      newPath: newPath,
      legacyPath: legacyPath,
    );
    expect(migrated, isTrue);
    expect(await File(newPath).readAsString(), 'legacy-db');
    // 旧文件保留作兜底，不删
    expect(await File(legacyPath).exists(), isTrue);
    // 不留临时文件
    expect(await File('$newPath.migrating').exists(), isFalse);
  });

  test('-wal / -shm 跟主文件一起迁移（未 checkpoint 的事务不能丢）', () async {
    await File(legacyPath).writeAsString('db');
    await File('$legacyPath-wal').writeAsString('wal');
    await File('$legacyPath-shm').writeAsString('shm');
    final migrated = await AppPaths.migrateLegacyDatabase(
      newPath: newPath,
      legacyPath: legacyPath,
    );
    expect(migrated, isTrue);
    expect(await File('$newPath-wal').readAsString(), 'wal');
    expect(await File('$newPath-shm').readAsString(), 'shm');
  });

  test('新位置已有库 → 不迁移、不覆盖', () async {
    await Directory(p.dirname(newPath)).create(recursive: true);
    await File(newPath).writeAsString('current-db');
    await File(legacyPath).writeAsString('stale-legacy-db');
    final migrated = await AppPaths.migrateLegacyDatabase(
      newPath: newPath,
      legacyPath: legacyPath,
    );
    expect(migrated, isFalse);
    expect(await File(newPath).readAsString(), 'current-db');
  });

  test('两边都没有（全新安装）→ 不迁移，不报错', () async {
    final migrated = await AppPaths.migrateLegacyDatabase(
      newPath: newPath,
      legacyPath: legacyPath,
    );
    expect(migrated, isFalse);
    expect(await File(newPath).exists(), isFalse);
  });

  test('新旧路径相同 → 不迁移', () async {
    await File(legacyPath).writeAsString('db');
    final migrated = await AppPaths.migrateLegacyDatabase(
      newPath: legacyPath,
      legacyPath: legacyPath,
    );
    expect(migrated, isFalse);
    expect(await File(legacyPath).readAsString(), 'db');
  });
}
