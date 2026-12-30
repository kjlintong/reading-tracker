import 'dart:convert';

import 'database.dart';
import 'date_range.dart';
import '../l10n/app_loc.dart';
import '../l10n/language_names.dart';
import '../models/book.dart';
import '../models/enums.dart';

/// 阅读报告流水线：**算数归本地、解读归模型、排版归模板**。
///
/// 背景：早先的写法是把整包数据塞给模型，让它一次做完「算数 + 解读 +
/// 排版」，生成结果直接存档。这带来三个必然的后果——
///   1. 数据里没有的指标（比如没有任何阅读记录时的「日均时长」）模型也得写，
///      于是只能编；
///   2. Markdown 结构由模型自由发挥，同一份数据重生成两次结构可能不一样；
///   3. 点名环节的书单是按 `updatedAt` 取前 60 本，批量导入后取到的全是
///      最后进来的「想读」书，已读的书一条都进不去，模型无书可点。
///
/// 所以这里把报告拆成四段，模型只做中间那段：
///   切片（本地） → 事实表（本地） → 解读（模型，输出 JSON） → 校验+渲染（本地）

/// 近期窗口天数。
///
/// 为什么需要它：年报和「全部时间」里，累计数字看不出读者**现在**还在不在
/// 读——去年读掉 40 本、今年一本没动的书架，「已读 40 本」和「一本没读」
/// 在累计数上是一样的。近 30 天是一个既能反映当下、又不至于样本太小的口径。
const int kRecencyDays = 30;

/// 稍宽的一档：近半年。
///
/// 30 天太短时会把「两个月前读完一批」误判成停读；180 天能看出趋势，
/// 又不至于被一年前的旧事稀释。两档并存，读者才知道自己是「这一阵没读」
/// 还是「大半年没读」。
const int kHalfYearDays = 180;

/// 周期至少跨这么天才单独统计近期窗口。
///
/// 月报里窗口和周期本身几乎重合，再给一份「近 30 天读完 3 本」只是把
/// 「本月读完 3 本」换个说法，还容易让模型写出重复的两句。
const int kRecencyMinSpanDays = 60;

/// 半年档只在更长的周期里给：跨度不到 8 个月时，它和周期本身也差不多。
const int kHalfYearMinSpanDays = 240;

// ---------------------------------------------------------------------------
// 段 1 · 切片
// ---------------------------------------------------------------------------

/// 周期内书籍按「阅读行为」分组。
///
/// 分组的意义：**书架规模不等于阅读行为**。一次性导入 400 本书不会让人
/// 变成「读了 400 本」，把想读的书和读完的书混在一起统计，得出的结论
/// 描述的是导入行为，不是阅读。
class ReportSlice {
  /// 周期内读完（`finishedAt` 落在周期内）。
  final List<Book> finished;

  /// 在读。
  final List<Book> reading;

  /// 在读但进度 < 15% —— 开了坑没填，最值得指出的一类。
  final List<Book> stalled;

  /// 周期内新入库的想读（按 `createdAt` 判定，是「加进书架」不是「读了」）。
  final List<Book> wishAdded;

  /// 有评分的书。
  final List<Book> rated;

  /// 周期内全部书（书架口径）。
  final List<Book> shelf;

  // --- 下面三组是「可以发给模型」的范围，上面的是本地统计口径 ---
  //
  // 分开的原因：书架画像数的是整座书架，而这份报告说的是这段时间。
  // 「架上 452 本、文学占三成」不需要书名也说得通；「本月读完《…》」必须有
  // 书名才有意义。既然对外的承诺是「发送本周期的书名清单」，能离开设备的
  // 就只有下面这三组。

  /// 周期内**真的读过**的在读书（[reading] 的子集）。
  final List<Book> activeReading;

  /// 同上：开了坑还没填的那部分（[stalled] 的子集）。
  final List<Book> activeStalled;

  /// 周期内读过或评过分的有评分书（[rated] 的子集）。
  final List<Book> activeRated;

  /// 周期内动过的全部书（去重）：模型可以点名的最大范围。
  final List<Book> activePool;

  /// 注意：这三个字段只有 [sliceBooks] 会算出真实值，别处一律留空。
  /// 空集合的语义是「本周期内没有可读的书」——宁可报告写得短，也不要让
  /// 随手拼出来的切片把没经过周期判定的书带出去。
  const ReportSlice({
    required this.finished,
    required this.reading,
    required this.stalled,
    required this.wishAdded,
    required this.rated,
    required this.shelf,
    this.activeReading = const [],
    this.activeStalled = const [],
    this.activeRated = const [],
    this.activePool = const [],
  });
}

/// 一本书在周期内有没有真的被读过。
///
/// 只认**行为时间**：开始读、读完、加入书架，外加落在区间内的手工阅读记录。
///
/// 刻意不认 `updatedAt`：那记录的是「这条数据什么时候被改过」——换一张封面、
/// 批量整理分类、跑一次数据库迁移都会刷新它。把它当活动证据，等于把整座
/// 书架都圈进本期，于是五年前读过的书也会出现在今年的年报里。
///
/// [range] 是「全部时间」时恒为真：那个口径的语义就是不过滤。
bool _touchedInPeriod(Book b, StatsRange range, Set<String> loggedIds) =>
    loggedIds.contains(b.id) ||
    range.containsIso(b.startedAt) ||
    range.containsIso(b.finishedAt) ||
    range.containsIso(b.createdAt);

/// 导入残条：这类条目进了书单只会让模型瞎点名（「近期加入的《Jiao Yi Xi
/// Tong Yu Fang Fa (Yua》」——那是被截断的文件名，不是一本书）。
///
/// 注意它只拦**阅读行为分组**，不拦书架口径：书架规模必须和 App 书架页
/// 上显示的数字对得上，否则用户会比着数，发现报告少算几十本。
bool _isJunkTitle(String t) {
  final s = t.trim();
  if (s.length <= 1) return true;
  const junk = {'目录', '新建文件夹', '新建文本文档', 'untitled', 'new folder'};
  if (junk.contains(s.toLowerCase())) return true;
  // 括号没闭合（"…(Yua"）或被截掉的尾巴（"(rary)" 是 Library 的残骸）
  final open = '('.allMatches(s).length;
  final close = ')'.allMatches(s).length;
  if (open != close) return true;
  if (s.contains('(rary)')) return true;
  return false;
}

/// ISO 字符串取日期部分（`2026-05-01T12:30:00` → `2026-05-01`）。
///
/// 精确到秒的时间戳对判断「什么时候读的」没有额外价值，只会让书单变长、
/// 让模型在无关的细节上分心。
String _day(String? iso) {
  if (iso == null) return '';
  final s = iso.trim();
  return s.length >= 10 ? s.substring(0, 10) : s;
}

/// 解析时间点，脏数据返回 null（不该让一条坏记录毁掉整份报告）。
DateTime? _moment(String? iso) {
  if (iso == null || iso.isEmpty) return null;
  return DateTime.tryParse(iso);
}

/// 是否落在 [since] 之后（含起点）。解析不出来的算「不在窗口内」。
bool _since(DateTime? t, DateTime since) => t != null && !t.isBefore(since);

ReportSlice sliceBooks({
  required List<Book> books,
  required StatsRange range,

  /// 周期内有过手工阅读记录的书 id。
  ///
  /// 纸质书的阅读多半只有这种痕迹（没有 startedAt、也可能还没读完），
  /// 缺了它会把一批真正在读的书误判成「本期没动过」。
  Set<String> loggedIds = const {},
}) {
  final finished = <Book>[];
  final reading = <Book>[];
  final stalled = <Book>[];
  final wishAdded = <Book>[];
  final rated = <Book>[];
  final shelf = <Book>[];
  final activeReading = <Book>[];
  final activeStalled = <Book>[];
  final activeRated = <Book>[];
  final activePool = <Book>[];
  final pooled = <String>{};

  void pool(Book b) {
    if (pooled.add(b.id)) activePool.add(b);
  }

  for (final b in books) {
    // 书架口径先收全量：规模数字要和 App 书架页一致，不能因为标题脏就少算
    shelf.add(b);
    if (_isJunkTitle(b.title)) continue;
    if (b.status == BookStatus.finished) {
      // 完成时间必须落在周期内才算「本期读完」：缺 finishedAt 的书无法
      // 归属到某个周期，硬塞进去会让「本月读了 N 本」这个数字失真。
      if (b.finishedAt != null && range.containsIso(b.finishedAt!)) {
        finished.add(b);
        pool(b);
      }
    } else if (b.status == BookStatus.reading) {
      reading.add(b);
      if (b.progressPercent < 15) stalled.add(b);
      // 「在读」是一个状态，不是一次动作：一本三年前翻开就再没动过的书，
      // 状态栏至今写着「在读」。所以它必须再过一遍 [_touchedInPeriod]，
      // 才能走进会发出去的清单。
      if (_touchedInPeriod(b, range, loggedIds)) {
        activeReading.add(b);
        pool(b);
        if (b.progressPercent < 15) activeStalled.add(b);
      }
    } else if (b.status == BookStatus.wish) {
      if (range.containsIso(b.createdAt)) {
        wishAdded.add(b);
        pool(b);
      }
    }
    if (b.rating > 0) {
      rated.add(b);
      if (_touchedInPeriod(b, range, loggedIds)) {
        activeRated.add(b);
        pool(b);
      }
    }
  }
  return ReportSlice(
    finished: finished,
    reading: reading,
    stalled: stalled,
    wishAdded: wishAdded,
    rated: rated,
    shelf: shelf,
    activeReading: activeReading,
    activeStalled: activeStalled,
    activeRated: activeRated,
    activePool: activePool,
  );
}

// ---------------------------------------------------------------------------
// 段 2 · 事实表
// ---------------------------------------------------------------------------

/// 所有数字都在这里算完，**模型不再负责算数**。
///
/// `hasLogs` 为 false 时不下发时长与连续天数——让模型对着 0 写「你的阅读
/// 节奏」是逼它编，不如干脆不给这个维度。
///
/// `recencyDays > 0` 时才带近期指标：月报里它们和周期本身重合，多给一份
/// 只会让模型把同一句话写两遍。半年档同理，只在跨度 ≥ `kHalfYearMinSpanDays`
/// 时才出现——30 天说「这一阵」，180 天说「这半年」，两者不同就说明趋势在变。
Map<String, dynamic> buildReportFacts(
  ReportSlice s, {
  int readingMinutes = 0,
  int streakDays = 0,
  bool hasLogs = false,
  List<Map<String, dynamic>>? plans,
  String periodEnd = '',
  int recencyDays = 0,
  int finishedRecent = 0,
  int wishAddedRecent = 0,
  int halfYearDays = 0,
  int finishedHalfYear = 0,
  int wishAddedHalfYear = 0,
}) {
  double avgRating = 0;
  if (s.rated.isNotEmpty) {
    avgRating = s.rated.map((b) => b.rating).reduce((a, b) => a + b) /
        s.rated.length;
  }

  final catCount = <String, int>{};
  final srcCount = <String, int>{};
  for (final b in s.shelf) {
    final c = b.categoryPrimary ?? kUncategorized;
    catCount[c] = (catCount[c] ?? 0) + 1;
    srcCount[b.source.label] = (srcCount[b.source.label] ?? 0) + 1;
  }
  final cats = catCount.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final srcs = srcCount.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return {
    // 'total' / 'wish' 是给报告页指标 chips 用的别名（shelfTotal / shelfWish
    // 说的是同一件事），保留两套是为了不动 chips 那边的取值。
    'total': s.shelf.length,
    'wish': s.shelf.where((b) => b.status == BookStatus.wish).length,
    'finished': s.finished.length,
    // 在读/停滞用期内口径：它们紧挨着「本期读完」，混口径会让模型写出
    // 「本期在读 8 本」而清单里只有 2 本这种自相矛盾的话。
    'reading': s.activeReading.length,
    'stalled': s.activeStalled.length,
    'wishAdded': s.wishAdded.length,
    'shelfTotal': s.shelf.length,
    'ratedCount': s.rated.length,
    'avgRating': double.parse(avgRating.toStringAsFixed(1)),
    if (periodEnd.isNotEmpty) 'periodEnd': periodEnd,
    if (recencyDays > 0) ...{
      'recentDays': recencyDays,
      'finishedRecent': finishedRecent,
      'wishAddedRecent': wishAddedRecent,
    },
    if (halfYearDays > 0) ...{
      'halfYearDays': halfYearDays,
      'finishedHalfYear': finishedHalfYear,
      'wishAddedHalfYear': wishAddedHalfYear,
    },
    'categoryTop': [
      for (final e in cats.take(6)) {'name': categoryLabel(e.key), 'count': e.value},
    ],
    'sourceTop': [
      for (final e in srcs.take(4)) {'name': e.key, 'count': e.value},
    ],
    'hasLogs': hasLogs,
    if (hasLogs) 'minutes': readingMinutes,
    if (hasLogs) 'streak': streakDays,
    if (plans != null && plans.isNotEmpty) 'plans': plans,
  };
}

// ---------------------------------------------------------------------------
// 段 2b · 衍生指标
// ---------------------------------------------------------------------------

/// 把原始计数换算成**读者自己不知道的**那几个数。
///
/// 这是「报告读着无聊」的解药。原样下发 `finished: 9 / wish: 452`，模型
/// 只能复述一遍——「你今年读了 9 本，还有 452 本想读」，这句话读者打开
/// App 一秒就能自己看出来，读完等于没读。真正有信息量的是换算后的东西：
/// 按这个速度清空想读要 50 年；最后一次读完是 148 天前；9 本其实只落在
/// 3 个月里。这些模型**算不出来**（它拿不到周期跨度与「今天」），必须由
/// 本地算好喂进去。
///
/// 算不出或没意义的指标整个不下发，绝不塞 0——模型对着 0 也要硬写一句。
Map<String, dynamic> derivedInsights({
  required ReportSlice slice,
  required StatsRange range,
  required DateTime anchor,
  required int spanDays,
}) {
  final out = <String, dynamic>{};

  // 最后一次读完距今多久。比「近半年读完 2 本」直白得多。
  DateTime? lastFinish;
  for (final b in slice.finished) {
    final d = _moment(b.finishedAt);
    if (d != null && (lastFinish == null || d.isAfter(lastFinish))) {
      lastFinish = d;
    }
  }
  if (lastFinish != null) {
    final days = anchor.difference(lastFinish).inDays;
    if (days > 0) out['silenceDays'] = days;
  }

  // 完成记录落在几个不同的月份。9 本铺在 9 个月与挤在 1 个月是完全
  // 不同的两种人，累计数字看不出这个差别。
  if (slice.finished.isNotEmpty) {
    final months = <String>{};
    for (final b in slice.finished) {
      final at = b.finishedAt;
      if (at != null && at.length >= 7) months.add(at.substring(0, 7));
    }
    if (months.isNotEmpty) out['finishedMonths'] = months.length;
  }

  // 按本期速度清空想读要几年。「452 本想读」是不可感的数字，
  // 「按今年的速度要 50 年」才是。
  final wish = slice.shelf.where((b) => b.status == BookStatus.wish).length;
  // 跨度过大（「全部时间」没有起点）或过小都算不出有意义的年化速度
  if (slice.finished.isNotEmpty && wish > 0 && spanDays >= 28 && spanDays <= 3660) {
    final perYear = slice.finished.length * 365.0 / spanDays;
    final years = wish / perYear;
    if (years.isFinite && years > 0) {
      out['backlogYears'] =
          years >= 10 ? years.round() : double.parse(years.toStringAsFixed(1));
    }
  }

  // 最大分类占书架的比例：说明书架是「围绕一条主线」还是「什么都收」。
  if (slice.shelf.isNotEmpty) {
    final counts = <String, int>{};
    for (final b in slice.shelf) {
      final c = b.categoryPrimary ?? kUncategorized;
      counts[c] = (counts[c] ?? 0) + 1;
    }
    final top = counts.values.reduce((a, b) => a > b ? a : b);
    out['topCategoryShare'] = (top * 100 / slice.shelf.length).round();
  }

  // 在读的书平均躺了多久：区分「正在读」与「开过头就放着」。
  if (slice.reading.isNotEmpty) {
    var sum = 0;
    for (final b in slice.reading) {
      final from = _moment(b.startedAt) ?? _moment(b.createdAt) ?? anchor;
      sum += anchor.difference(from).inDays;
    }
    final age = (sum / slice.reading.length).round();
    if (age > 0) out['readingAgeDays'] = age;
  }

  // 评分分布：只有平均分看不出「给分很松」还是「很少打高分」。
  if (slice.rated.isNotEmpty) {
    final byStar = <String>{};
    for (final star in [5, 4, 3, 2, 1]) {
      final n = slice.rated.where((b) => b.rating == star).length;
      if (n > 0) byStar.add('$star★×$n');
    }
    if (byStar.isNotEmpty) out['ratingSpread'] = byStar.join(' ');
  }

  // 读完却没评分：读了不做记录的比例，比「平均几分」更能说明习惯。
  final unrated = slice.finished.where((b) => b.rating <= 0).length;
  if (unrated > 0) out['unratedFinished'] = unrated;

  // 高分书里有多少是本期读完的：口味与正在读的东西是不是同一条线。
  // 给过 8 本 4 分以上、其中只有 1 本出自本期，说的是「今年的阅读已经
  // 偏离了你真正喜欢的那条线」——这是全篇最值得说的一句，且只有本地算得出。
  final high = slice.rated.where((b) => b.rating >= 4);
  if (high.isNotEmpty) {
    out['highRated'] = high.length;
    final inPeriod = high.where((b) =>
        b.finishedAt != null && range.containsIso(b.finishedAt!)).length;
    out['highRatedPeriod'] = inPeriod;
  }

  return out;
}

// ---------------------------------------------------------------------------
// 书单：按相关性排序，不是按更新时间
// ---------------------------------------------------------------------------

/// 一条书单条目。
///
/// 带上时间是刻意的：同样标着「想读」，上周加进去的和两年前加进去的完全
/// 不是一回事——前者说明现在想读，后者多半只是当年随手收的。没有日期，
/// 模型只能把它们当成同等的「当前意图」，结论自然会跑偏。
Map<String, dynamic> _bookEntry(Book b, {DateTime? recentSince}) {
  final finished = _moment(b.finishedAt);
  final started = _moment(b.startedAt);
  final added = _moment(b.createdAt);
  // 「近期」说的是**阅读行为**，不是入库时间。
  //
  // 一次批量导入会把几百本书的 createdAt 刷成同一天；拿它判近期，五月
  // 读完的书也会被标成「刚读的」，标记就失去了区分度。所以有行为时间就
  // 看行为时间，实在没有（想读的书还没动过）才退回加入时间。
  final touched = finished ?? started ?? added;
  final recent = recentSince != null && _since(touched, recentSince);
  return {
    'id': b.id,
    'title': b.title,
    if (b.authors.isNotEmpty) 'author': b.authors.first,
    if (b.categoryPrimary != null) 'category': categoryLabel(b.categoryPrimary!),
    'status': b.status.name,
    if (b.rating > 0) 'rating': b.rating,
    if (b.progressPercent > 0) 'progress': b.progressPercent.round(),
    if (b.finishedAt != null) 'finishedAt': _day(b.finishedAt),
    if (b.startedAt != null) 'startedAt': _day(b.startedAt),
    'addedAt': _day(b.createdAt),
    // 模型不擅长拿两个日期比大小，本地算好直接给结论。
    if (recent) 'recent': true,
  };
}

/// 供模型点名的书单：已读 > 在读 > 有评分 > 新入库。
///
/// 排序逻辑是修掉旧实现的关键——旧实现取 `books.take(60)`，而列表默认
/// 按 `updatedAt` 降序，批量导入后拿到的是最后导入的一批想读书。
/// 组内再按**时间倒序**：最近读完、最近加进来的排在最前，它们才代表当下。
List<Map<String, dynamic>> buildBookList(
  ReportSlice s, {
  DateTime? recentSince,
}) {
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};

  // 不做数量截断（Ryan 2026-12-28 决策）：报告要的就是当期完整记录，
  // 发多少条由周期内实际记录数决定，隐私政策也已如实披露这一点。
  // 范围仍严格限于周期切片（finished/activeReading/activeRated/wishAdded），
  // 不向全库借书。
  void add(Iterable<Book> src) {
    for (final b in src) {
      if (!seen.add(b.id)) continue;
      out.add(_bookEntry(b, recentSince: recentSince));
    }
  }

  // 在读与已评分必须取 [activeReading] / [activeRated]：那才是周期内的书。
  // 取宽口径的 [s.reading] 会把「三年前翻开就没再动、状态栏至今写着在读」的
  // 老书一起发出去——那正是这里要堵的口子。
  add([...s.finished]
    ..sort((a, b) => (b.finishedAt ?? '').compareTo(a.finishedAt ?? '')));
  // 先拷贝再排序：切片可能来自 const 列表（测试里常见），就地 sort 会抛
  // "Cannot modify an unmodifiable list"。
  add([...s.activeReading]
    ..sort((a, b) => b.progressPercent.compareTo(a.progressPercent)));
  add([...s.activeRated]..sort((a, b) => b.rating.compareTo(a.rating)));
  add([...s.wishAdded]..sort((a, b) => b.createdAt.compareTo(a.createdAt)));
  return out;
}

/// 下一步计划的候选书目：正在看的 + 最近想看的 + 接得上已证明口味的库存。
///
/// 有了这份清单，模型推荐的是**你书架上真实存在的书**；没有它，模型会
/// 凭空推荐一本《XXX》，而那本书你根本没有。
List<Map<String, dynamic>> buildNextCandidates(
  ReportSlice s, {
  DateTime? recentSince,
}) {
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};

  // 同样不做数量截断：候选有多少发多少（范围仍限周期 activePool）。
  void add(Iterable<Book> src) {
    for (final b in src) {
      if (!seen.add(b.id)) continue;
      out.add(_bookEntry(b, recentSince: recentSince));
    }
  }

  // 候选池整段只用 [activePool] ——周期内动过的书。
  //
  // 这里原先从 [s.shelf] 全库取：挑出来的是「书架上真实存在」的书没错，
  // 但它们跟这段时间毫无关系。一次批量整理分类会把上千本旧书的 updatedAt
  // 刷成同一天，于是它们全部通过了外层的时间过滤，然后在这儿被当成「可以
  // 提一句的书」递交出去。推荐不向全库借书，这是这条流水线的底线。

  // 1) 在读优先：先填坑再开新的
  add(s.activeReading);

  // 2) 最近加入的想读
  final recentWish = s.wishAdded.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  add(recentWish);

  // 3) 与本期高分书同分类的未读——让推荐接得上刚刚验证过的口味
  final likedCats = s.activeRated
      .where((b) => b.rating >= 4 && b.categoryPrimary != null)
      .map((b) => b.categoryPrimary!)
      .toSet();
  if (likedCats.isNotEmpty) {
    add(
      s.activePool.where((b) =>
          b.status == BookStatus.wish &&
          b.categoryPrimary != null &&
          likedCats.contains(b.categoryPrimary)),
    );
  }

  // 4) 本期读过的作者的其他书
  final readAuthors = {
    for (final b in [...s.finished, ...s.activeRated])
      for (final a in b.authors) a,
  };
  if (readAuthors.isNotEmpty) {
    add(
      s.activePool.where((b) =>
          b.status == BookStatus.wish &&
          b.authors.any(readAuthors.contains)),
    );
  }
  return out;
}

// ---------------------------------------------------------------------------
// 组装：一次算出模型需要的一切
// ---------------------------------------------------------------------------

/// 交给模型的一整套输入。单独成类是为了让调用方（报告页）不需要关心
/// 切片、事实表、书单三者的构造顺序。
class ReportBundle {
  final ReportSlice slice;
  final Map<String, dynamic> facts;
  final List<Map<String, dynamic>> bookList;
  final List<Map<String, dynamic>> nextCandidates;

  /// 模型唯一允许引用的书 id（书单 + 候选），校验层拿它做白名单。
  final Set<String> knownIds;

  /// id → 书名，渲染时把 id 还原成《书名》。
  final Map<String, String> titleById;

  const ReportBundle({
    required this.slice,
    required this.facts,
    required this.bookList,
    required this.nextCandidates,
    required this.knownIds,
    required this.titleById,
  });
}

Future<ReportBundle> buildReportBundle({
  required BookRepository repo,
  required List<Book> books,
  required StatsRange range,
}) async {
  // 先取本周期的手工阅读记录：纸质书常常只有这一种痕迹，没有它就只能靠
  // startedAt / finishedAt / createdAt 推断「本期有没有读过」。
  final loggedIds = await repo.loggedBookIds(range);
  final slice = sliceBooks(books: books, range: range, loggedIds: loggedIds);

  // 当期口径（P1-08）：minutes 只算本周期内的阅读活动（此前误用全时段
  // totalReadingMinutes，月报里会出现「本月读了全年时长」）；streak 以
  // 周期末（或今天，取较早者）为锚点。没有阅读记录就不谈时长。
  final activity = await repo.readingActivity(range);
  final minutes = activity.minutes;
  final nowForStreak = DateTime.now();
  final rangeEnd = range.to;
  final streakAnchor = (rangeEnd != null && rangeEnd.isBefore(nowForStreak))
      ? rangeEnd.subtract(const Duration(days: 1))
      : nowForStreak;
  final streak = await repo.readingStreakDays(
      asOf: streakAnchor, endAtLastActiveDay: rangeEnd != null);
  final hasLogs = minutes > 0 || streak > 0;

  // 计划只取这个周期内仍然有效的：把一条早就删掉的计划塞进去，
  // 模型会拿它当近况分析。
  final plans = <Map<String, dynamic>>[];
  for (final pr in await repo.activePlanProgress()) {
    final created = DateTime.tryParse(pr.plan.createdAt);
    if (created != null && !range.containsIso(pr.plan.createdAt)) continue;
    plans.add(pr.toReportJson());
  }

  // 近期窗口的锚点取「周期末」与「现在」中较早的那个。
  //
  // 直接用周期末会出事：今年年报的 `to` 是明年 1 月 1 日，减 30 天得到
  // 12 月初——一个未来的日期，于是「近 30 天读完」恒为 0，而刚读完的书
  // 一条都进不来。真实口径是「截止到今天」。
  final now = DateTime.now();
  final end = range.to ?? now;
  final anchor = end.isBefore(now) ? end : now;
  final spanDays = range.from == null ? 1 << 30 : end.difference(range.from!).inDays;
  final useRecency = spanDays >= kRecencyMinSpanDays;
  final useHalfYear = spanDays >= kHalfYearMinSpanDays;
  final recentSince = anchor.subtract(const Duration(days: kRecencyDays));
  final halfSince = anchor.subtract(const Duration(days: kHalfYearDays));
  // 书单的 recent 标记只用短窗口：它是「眼下」的同义词，宽窗口会把它稀释掉
  final recent = useRecency ? recentSince : null;
  int countSince(
    Iterable<Book> src,
    String? Function(Book) at,
    DateTime since,
    bool on,
  ) =>
      on ? src.where((b) => _since(_moment(at(b)), since)).length : 0;

  final facts = buildReportFacts(
    slice,
    readingMinutes: minutes,
    streakDays: streak,
    hasLogs: hasLogs,
    plans: plans.isEmpty ? null : plans,
    periodEnd: _day(anchor.toIso8601String()),
    recencyDays: useRecency ? kRecencyDays : 0,
    finishedRecent:
        countSince(slice.finished, (b) => b.finishedAt, recentSince, useRecency),
    wishAddedRecent:
        countSince(slice.wishAdded, (b) => b.createdAt, recentSince, useRecency),
    halfYearDays: useHalfYear ? kHalfYearDays : 0,
    finishedHalfYear:
        countSince(slice.finished, (b) => b.finishedAt, halfSince, useHalfYear),
    wishAddedHalfYear:
        countSince(slice.wishAdded, (b) => b.createdAt, halfSince, useHalfYear),
  );
  // 衍生指标最后合并：它们依赖窗口锚点与周期跨度，只有这里才算得出来
  facts.addAll(derivedInsights(
    slice: slice,
    range: range,
    anchor: anchor,
    spanDays: spanDays,
  ));
  final bookList = buildBookList(slice, recentSince: recent);
  final nextCandidates = buildNextCandidates(slice, recentSince: recent);

  return ReportBundle(
    slice: slice,
    facts: facts,
    bookList: bookList,
    nextCandidates: nextCandidates,
    knownIds: {
      for (final e in bookList) '${e['id']}',
      ...{for (final e in nextCandidates) '${e['id']}'},
    },
    titleById: {for (final b in slice.shelf) b.id: b.title},
  );
}

// ---------------------------------------------------------------------------
// 段 3 · 模型解读的提示词（不再包含任何排版要求）
// ---------------------------------------------------------------------------

/// 事实表里允许引用的占位符。模型写 `[[finished]]`，渲染时本地替换，
/// 这样报告里的数字不可能与数据库不一致。
const List<String> kFactPlaceholders = [
  'finished',
  'reading',
  'stalled',
  'wishAdded',
  'shelfTotal',
  'ratedCount',
  'avgRating',
  'recentDays',
  'finishedRecent',
  'wishAddedRecent',
  'halfYearDays',
  'finishedHalfYear',
  'wishAddedHalfYear',
  'minutes',
  'streak',
  // 衍生指标：模型只有引用它们，报告才说得出现成数字说不出的话
  'silenceDays',
  'finishedMonths',
  'backlogYears',
  'topCategoryShare',
  'readingAgeDays',
  'ratingSpread',
  'unratedFinished',
  'highRated',
  'highRatedPeriod',
];

String buildInsightsPrompt({
  required Map<String, dynamic> facts,
  required List<Map<String, dynamic>> bookList,
  required List<Map<String, dynamic>> nextCandidates,
  required String languageCode,
}) {
  final hasLogs = facts['hasLogs'] == true;
  // 没有阅读记录时干脆不提时长类维度：让模型对着 0 写「你的阅读节奏」，
  // 等于逼它编。
  final missing = hasLogs
      ? ''
      : '\n- There are NO reading-time logs in the data. '
          'Never mention reading duration, daily average, consecutive days, '
          'or abandonment rate. Those dimensions simply do not exist here.';
  // 计划是读者自己下的注，没达成不等于失败——这条与风格无关，任何语气
  // 都不许把「没完成」写成道德问题。没有计划时整段不发，避免模型硬凑一节。
  final planNote = (facts['plans'] as List?)?.isNotEmpty == true
      ? '\n- "plans" holds goals the reader set for themselves. State each '
          'with numbers (target vs actual). For unmet goals describe the '
          'pattern (e.g. "every Wednesday dropped out"), never moralize — '
          'missing a goal is not a failure.'
      : '';
  // 时间口径：书单里的日期说的是「什么时候发生的」，不代表同等重要。
  final timeNote = StringBuffer('\n- Every book entry carries dates: '
      '"addedAt" (when it entered the shelf), "finishedAt"/"startedAt" when present.');
  final periodEnd = facts['periodEnd'];
  if (periodEnd is String && periodEnd.isNotEmpty) {
    timeNote.write(' The period ends on $periodEnd. A book added years ago is '
        'not the same signal as one added days ago.');
  }
  // 近期窗口可能只有一档（月报/季报），也可能两档（年报、全部时间）。
  // 两档的数字不一样本身就是信息：近 30 天为 0 而近半年有 10 本，说的是
  // 「这一阵停了」，与「一直在读但最近慢下来」是两回事。
  final windows = <String>[];
  if (facts['recentDays'] is int) {
    windows.add('[[recentDays]] days ([[finishedRecent]] finished, '
        '[[wishAddedRecent]] wishlist added)');
  }
  if (facts['halfYearDays'] is int) {
    windows.add('[[halfYearDays]] days ([[finishedHalfYear]] finished, '
        '[[wishAddedHalfYear]] wishlist added)');
  }
  final recencyNote = windows.isEmpty
      ? ''
      : '\n- RECENCY: the period is also measured over shorter windows — '
          '${windows.join('; ')}. '
          'A book entry marked "recent": true was touched inside the shortest '
          'window; those describe where the reader is NOW, prefer them when '
          'naming books and planning next reads. '
          'When the short window shows far less than the long one, say so — '
          'that gap is the most useful thing in the data. '
          'A wishlist entry untouched through the longest window is old '
          'backlog — never present it as a current intention.';

  // 只列事实表里真实存在的键：缺了却仍写在列表里，模型会照着写一个
  // 渲染时变成破折号的占位符。
  final usable = kFactPlaceholders.where((k) => facts.containsKey(k)).toList();

  final b = StringBuffer()
    ..writeln('You turn a reader\'s data into insight. Output JSON only.')
    ..writeln()
    ..writeln('FACTS (already computed — never recalculate or contradict them):')
    ..writeln(jsonEncode(facts))
    ..writeln()
    ..writeln('PLACEHOLDERS: when a sentence needs a number from FACTS, write '
        'the placeholder instead: ${usable.map((k) => '[[$k]]').join(', ')}.')
    ..writeln('Example: "You finished [[finished]] books this period." '
        'Never invent a number, and never leave an unresolved placeholder.')
    ..writeln()
    ..writeln('BOOKS (id / title / author / category / status / rating / '
        'progress / dates):')
    ..writeln(jsonEncode(bookList))
    ..writeln()
    ..writeln('NEXT-CANDIDATES (books on the shelf to consider for the next plan):')
    ..writeln(jsonEncode(nextCandidates))
    ..writeln()
    ..writeln('OUTPUT this exact JSON shape:')
    ..writeln('''{
  "headline": "one sentence that judges the period - never a number restatement",
  "overview": ["..."],
  "activity": ["..."],
  "shelf": ["..."],
  "habits": ["..."],
  "naming": [{"id": "<book id from BOOKS>", "line": "..."}],
  "profile": "...",
  "nextPlan": {
    "focus": "one sentence on what to do first",
    "reads": [{"id": "<book id from NEXT-CANDIDATES>", "why": "..."}],
    "rhythm": "ordering and pacing"
  }
}''')
    ..writeln()
    ..writeln('RULES:')
    // 「无聊」的病根就在这两条：模型最省力的写法是把 FACTS 复述一遍，
    // 而复述出来的东西读者打开 App 一秒就能自己看到，读完等于没读。
    ..writeln('- NEVER just restate a count. "You finished [[finished]] books" '
        'is not an insight. Say what the number MEANS.')
    ..writeln('- Prefer the DERIVED facts (silenceDays, backlogYears, '
        'finishedMonths, topCategoryShare, readingAgeDays, ratingSpread, '
        'highRated vs highRatedPeriod). They are conversions the reader '
        'cannot do in their head — that is where the insight lives.')
    ..writeln('- Each section answers its own question: "overview" = one '
        'judgement on the period; "activity" = when reading happened and '
        'when it stopped; "shelf" = what the composition implies for '
        'choosing what to read; "habits" = a pattern that REPEATED, not a '
        'summary of the numbers.')
    ..writeln('- Never repeat the same fact in two sections, and never use '
        'the same sentence shape twice in a row.')
    ..writeln('- Two specific observations beat five generic ones. If a '
        'section can only produce filler, leave it empty.')
    ..writeln('- Every "id" MUST come from BOOKS or NEXT-CANDIDATES. '
        'Never invent a book or an id.')
    ..writeln('- Every claim must be traceable to FACTS or to a listed book. '
        'If you cannot back it up, leave the array empty.')
    ..writeln('- 2-5 items per array. Empty arrays are fine and preferred '
        'over filler.')
    ..writeln('- "profile" describes reading taste only (finished + rated books). '
        'Never infer taste from the wishlist — an imported backlog is not a preference.')
    ..writeln('- "shelf" describes composition only (what is on the shelf), '
        'no taste judgments.')
    ..writeln('- "nextPlan" must be concrete: pick from NEXT-CANDIDATES, '
        'put the in-progress books first, and say why in that order.')
    ..writeln('- A spike in "wishAdded" usually means a one-off bulk import, '
        'not a change of appetite. Cross-check "sourceTop": when most of the '
        'shelf came from a single source, describe it as an import, not as '
        'what the reader wants to read. The same caveat applies to '
        '"readingAgeDays": right after a bulk import it means the books were '
        'marked as reading the day they arrived, not that they have been '
        'read for days.')
    ..writeln('- Stay inside reading: what to read, how to read, how to record. '
        'Never comment on how books were acquired, never push reviews, '
        'sharing, or streaks, and pass no judgment beyond reading.')
    ..writeln('- Do not write Markdown, headings, or book brackets. Plain text only.')
    ..write(timeNote)
    ..write(recencyNote)
    ..write(missing)
    ..write(planNote);

  // 报告语言跟随 App 语言：App 支持的语言都能用，不是只有中英两档。
  // persona 与风格指令故意写英文（给模型看，遵循度更高），所以正文语言
  // 只能靠这一段锁死。
  final name = languageName(languageCode);
  b.write('\n\nLANGUAGE: write every field value in $name '
      '(language code "$languageCode"). Foreign book titles may stay in their '
      'original script, but the narrative must be in $name only — never mix '
      'languages.');
  return b.toString();
}

// ---------------------------------------------------------------------------
// 段 4 · 校验
// ---------------------------------------------------------------------------

class ReportNaming {
  final String id;
  final String line;
  const ReportNaming({required this.id, required this.line});
}

class ReportPayload {
  final String? headline;
  final List<String> overview;
  final List<String> activity;
  final List<String> shelf;
  final List<String> habits;
  final List<ReportNaming> naming;
  final String? profile;
  final List<ReportNaming> nextReads;
  final String? nextFocus;
  final String? nextRhythm;
  const ReportPayload({
    this.headline,
    this.overview = const [],
    this.activity = const [],
    this.shelf = const [],
    this.habits = const [],
    this.naming = const [],
    this.profile,
    this.nextReads = const [],
    this.nextFocus,
    this.nextRhythm,
  });

  bool get isEmpty =>
      (headline == null || headline!.trim().isEmpty) &&
      overview.isEmpty &&
      activity.isEmpty &&
      shelf.isEmpty &&
      habits.isEmpty &&
      naming.isEmpty &&
      (profile == null || profile!.trim().isEmpty) &&
      nextReads.isEmpty;
}

String _stripFence(String raw) {
  var s = raw.trim();
  if (s.startsWith('```')) {
    s = s.replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '');
    if (s.endsWith('```')) s = s.substring(0, s.length - 3);
  }
  return s.trim();
}

List<String> _strList(Object? v, {int cap = 6}) {
  if (v is! List) return const [];
  final out = <String>[];
  for (final e in v) {
    final s = '$e'.trim();
    if (s.isNotEmpty) out.add(s);
    if (out.length >= cap) break;
  }
  return out;
}

/// 解析并校验模型输出。
///
/// 校验是这套流程的保险丝：**点名与推荐里出现的书必须来自下发清单**，
/// 否则模型一句《XXX》就能凭空造出一本你没读过的书。
ReportPayload parseReportPayload(
  String raw, {
  required Set<String> knownBookIds,
}) {
  Map<String, dynamic>? obj;
  try {
    obj = jsonDecode(_stripFence(raw)) as Map<String, dynamic>?;
  } catch (_) {
    return const ReportPayload();
  }
  if (obj == null) return const ReportPayload();

  String? str(Object? v) {
    final s = '$v'.trim();
    return s.isEmpty || s == 'null' ? null : s;
  }

  List<ReportNaming> namings(Object? v, Set<String> pool) {
    if (v is! List) return const [];
    final out = <ReportNaming>[];
    for (final e in v) {
      if (e is! Map) continue;
      final id = '${e['id'] ?? ''}'.trim();
      final line = str(e['line'] ?? e['why'] ?? e['text']);
      if (id.isEmpty || line == null) continue;
      if (!pool.contains(id)) continue; // 不在下发清单 → 幻觉，丢弃
      out.add(ReportNaming(id: id, line: line));
    }
    return out;
  }

  final plan = obj['nextPlan'];
  final planMap = plan is Map ? plan : const <String, dynamic>{};

  return ReportPayload(
    headline: str(obj['headline']),
    overview: _strList(obj['overview']),
    activity: _strList(obj['activity']),
    shelf: _strList(obj['shelf']),
    habits: _strList(obj['habits']),
    naming: namings(obj['naming'], knownBookIds),
    profile: str(obj['profile']),
    nextReads: namings(planMap['reads'], knownBookIds),
    nextFocus: str(planMap['focus']),
    nextRhythm: str(planMap['rhythm']),
  );
}

// ---------------------------------------------------------------------------
// 段 5 · 渲染
// ---------------------------------------------------------------------------

String _fill(String text, Map<String, dynamic> facts) {
  return text.replaceAllMapped(RegExp(r'\[\[(\w+)\]\]'), (m) {
    final v = facts[m.group(1)];
    return v == null ? '—' : '$v';
  });
}

/// 把结构化结果拼成 Markdown。结构恒定，风格只影响措辞不影响排版。
String renderReport(
  ReportPayload p, {
  required Map<String, dynamic> facts,
  required Map<String, String> titleById,
}) {
  final out = StringBuffer();
  void section(String title, List<String> lines) {
    if (lines.isEmpty) return; // 空节直接省略，不硬凑
    out.writeln('## $title');
    for (final l in lines) {
      out.writeln('- ${_fill(l, facts)}');
    }
    out.writeln();
  }

  final head = p.headline;
  if (head != null && head.trim().isNotEmpty) {
    out.writeln('## ${appLoc.s_9f2c1d4e}');
    out.writeln(_fill(head, facts));
    out.writeln();
    if (p.overview.isNotEmpty) {
      for (final l in p.overview) {
        out.writeln('- ${_fill(l, facts)}');
      }
      out.writeln();
    }
  }

  section(appLoc.s_0f2b6c1a, p.activity);
  section(appLoc.s_7d1a4e35, p.shelf);
  section(appLoc.s_3c58b0d2, p.habits);

  if (p.naming.isNotEmpty) {
    out.writeln('## ${appLoc.s_4b7e2a19}');
    for (final n in p.naming) {
      final t = titleById[n.id] ?? '';
      // 破折号在这里补：模型只给一句话，让它自己带标点会时有时无
      out.writeln('- 《$t》— ${_fill(n.line, facts)}');
    }
    out.writeln();
  }

  if (p.profile != null && p.profile!.trim().isNotEmpty) {
    out.writeln('## ${appLoc.s_6e39f7c4}');
    out.writeln(_fill(p.profile!, facts));
    out.writeln();
  }

  final focus = p.nextFocus;
  if (focus != null || p.nextReads.isNotEmpty || p.nextRhythm != null) {
    out.writeln('## ${appLoc.s_1a8d53f6}');
    if (focus != null) out.writeln(_fill(focus, facts));
    if (p.nextReads.isNotEmpty) {
      out.writeln();
      for (final n in p.nextReads) {
        final t = titleById[n.id] ?? '';
        out.writeln('- 《$t》— ${_fill(n.line, facts)}');
      }
    }
    final rhythm = p.nextRhythm;
    if (rhythm != null) {
      out.writeln();
      out.writeln(_fill(rhythm, facts));
    }
    out.writeln();
  }

  return out.toString().trim();
}
