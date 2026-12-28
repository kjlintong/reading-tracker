/// Phase 1 领域层公共契约：分页、错误、日期区间。
///
/// 这一层是 UI 与未来 Local Bridge / MCP 共用的业务口径入口。
/// 约定（P1-05）：
/// - 时间戳用 ISO8601 字符串；日历日期用 `YYYY-MM-DD`，两者不混用。
/// - 分页统一 [PageRequest] / [PagedResult]，limit 有硬上限，
///   避免外部 Agent 一次把整库拉走。
/// - 业务错误统一抛 [ServiceError]，带稳定机器码 [ServiceError.code]，
///   Facade 把它转成 JSON 错误信封，UI 可按 code 本地化。
library;

/// 领域服务错误。code 为稳定机器码，不随文案变化。
class ServiceError implements Exception {
  /// invalid_argument / not_found / permission_denied / conflict / internal
  final String code;
  final String message;

  const ServiceError(this.code, this.message);

  factory ServiceError.invalidArgument(String message) =>
      ServiceError('invalid_argument', message);
  factory ServiceError.notFound(String message) =>
      ServiceError('not_found', message);
  factory ServiceError.permissionDenied(String message) =>
      ServiceError('permission_denied', message);

  Map<String, dynamic> toJson() => {'code': code, 'message': message};

  @override
  String toString() => 'ServiceError($code): $message';
}

/// 分页请求。limit 默认 50、上限 200；offset 不得为负。
class PageRequest {
  final int limit;
  final int offset;

  const PageRequest({this.limit = 50, this.offset = 0});

  static const int maxLimit = 200;

  /// 校验并钳制。非法值抛 [ServiceError] 而不是静默修正——
  /// 外部调用方传错参数应该明确知道，而不是拿到一份被改过的分页。
  PageRequest validated() {
    if (limit <= 0) {
      throw ServiceError.invalidArgument('limit must be positive');
    }
    if (offset < 0) {
      throw ServiceError.invalidArgument('offset must not be negative');
    }
    return PageRequest(
      limit: limit > maxLimit ? maxLimit : limit,
      offset: offset,
    );
  }

  /// 对已排序的完整列表做内存分页（书架量级下足够，见 stats_aggregate 说明）。
  PagedResult<T> paginate<T>(List<T> sorted) {
    final p = validated();
    final total = sorted.length;
    if (p.offset >= total) {
      return PagedResult(items: const [], total: total, page: p);
    }
    final end = (p.offset + p.limit) > total ? total : p.offset + p.limit;
    return PagedResult(
      items: sorted.sublist(p.offset, end),
      total: total,
      page: p,
    );
  }
}

/// 分页结果。total 是过滤后的总条数，不是本页条数。
class PagedResult<T> {
  final List<T> items;
  final int total;
  final PageRequest page;

  const PagedResult({required this.items, required this.total, required this.page});

  bool get hasMore => page.offset + items.length < total;

  Map<String, dynamic> toJson(Map<String, dynamic> Function(T) encode) => {
        'items': items.map(encode).toList(),
        'total': total,
        'limit': page.limit,
        'offset': page.offset,
        'hasMore': hasMore,
      };
}

/// 日历日期区间（闭区间，`YYYY-MM-DD`）。null 表示该端不限。
class DateRange {
  final String? from;
  final String? to;

  const DateRange({this.from, this.to});

  static final _dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  DateRange validated() {
    for (final v in [from, to]) {
      if (v != null && !_dateRe.hasMatch(v)) {
        throw ServiceError.invalidArgument(
            'date must be YYYY-MM-DD, got: $v');
      }
    }
    if (from != null && to != null && from!.compareTo(to!) > 0) {
      throw ServiceError.invalidArgument('date_from must not be after date_to');
    }
    return this;
  }

  /// ISO 时间戳或日期串是否落在区间内（按日历日期比较，取前 10 位）。
  bool containsIso(String? iso) {
    if (iso == null || iso.length < 10) return from == null && to == null;
    final day = iso.substring(0, 10);
    if (from != null && day.compareTo(from!) < 0) return false;
    if (to != null && day.compareTo(to!) > 0) return false;
    return true;
  }
}
