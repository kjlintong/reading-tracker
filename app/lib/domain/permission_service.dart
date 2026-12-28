import '../data/database.dart';
import 'common.dart';

/// 权限范围。笔记正文是高敏感内容，独立授权、默认拒绝
/// （目标架构红线 6）；截图上传沿用既有 `image_llm_consent` 设置。
enum PermissionScope { notesAccess, imageUpload }

/// 统一权限门控（Phase 1 建立模型，Phase 3/4 由 Local Bridge 强制校验）。
///
/// 存储走 settings 表，与既有 `image_llm_consent` 同一通道。
/// 注意：settings 会随备份迁移，恢复到另一台设备时授权状态一并带过去；
/// Phase 3 接入外部 Agent 前应再确认一次（见 Phase 1 汇报遗留项）。
class PermissionService {
  final BookRepository _repo;
  PermissionService(this._repo);

  static const notesAccessKey = 'notes_access';
  static const imageUploadKey = 'image_llm_consent';

  Future<bool> isGranted(PermissionScope scope) async {
    final key = switch (scope) {
      PermissionScope.notesAccess => notesAccessKey,
      PermissionScope.imageUpload => imageUploadKey,
    };
    // 默认拒绝：没存过、存的不是 'true'，一律视为未授权。
    return await _repo.getSetting(key) == 'true';
  }

  Future<void> setGranted(PermissionScope scope, bool granted) async {
    final key = switch (scope) {
      PermissionScope.notesAccess => notesAccessKey,
      PermissionScope.imageUpload => imageUploadKey,
    };
    await _repo.setSetting(key, granted ? 'true' : 'false');
  }

  /// 笔记正文访问门控。未授权抛 permission_denied，
  /// 调用方不得用空结果冒充「没有笔记」——两者语义完全不同。
  Future<void> requireNotesAccess() async {
    if (!await isGranted(PermissionScope.notesAccess)) {
      throw ServiceError.permissionDenied(
          'notes_access is not granted; note content requires separate consent');
    }
  }
}
