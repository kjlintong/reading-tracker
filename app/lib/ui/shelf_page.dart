import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import '../l10n/app_loc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:desktop_drop/desktop_drop.dart';
import '../models/book.dart';
import '../models/enums.dart';
import '../providers.dart';
import '../domain/domain.dart';
import '../import/csv_books.dart';
import '../l10n/app_localizations.dart';
import 'book_detail_page.dart';
import 'add_book_sheet.dart';
import 'book_cover.dart';
import 'auto_shelve_notice.dart';

/// 排序方式 → SQL orderBy
///
/// 显示名不能放进枚举构造函数：枚举常量的实参必须是编译期常量，
/// 而 `appLoc.*` 是运行时取值。所以只把 orderBy 存为字段，label 用 getter 算。
enum ShelfSort {
  updated('updatedAt DESC'),
  finished('finishedAt DESC'),
  rating('rating DESC'),
  progress('progressPercent DESC'),
  title('title ASC');

  final String orderBy;
  const ShelfSort(this.orderBy);

  String get label => switch (this) {
        ShelfSort.updated => appLoc.s_9b3c95d4,
        ShelfSort.finished => appLoc.s_97428491,
        ShelfSort.rating => appLoc.s_8f38c041,
        ShelfSort.progress => appLoc.s_50a7317f,
        ShelfSort.title => appLoc.s_b5538557,
      };
}

/// 书架页：网格 / 列表双视图 + 状态、来源、分类筛选 + 搜索 + 排序
class ShelfPage extends ConsumerStatefulWidget {
  const ShelfPage({super.key});

  @override
  ConsumerState<ShelfPage> createState() => _ShelfPageState();
}

class _ShelfPageState extends ConsumerState<ShelfPage> {
  BookStatus? _status;
  BookSource? _source;
  String? _category;
  String? _tag;
  ShelfSort _sort = ShelfSort.updated;
  bool _grid = true;
  String _keyword = '';
  final _searchCtrl = TextEditingController();
  bool _dragging = false;

  /// 查询结果缓存为 state 字段。
  ///
  /// 不要在 build 里直接写 `future: _load()`：那样每次重建都会生成新 Future，
  /// FutureBuilder 识别到 future 变化会重新订阅并再次触发重建，
  /// 结果是界面永远停在 loading（真机上表现为书架一直转圈）。
  late Future<List<Book>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  /// 筛选条件变化后主动重查
  ///
  /// 注意：不能在 setState 回调里直接写 `_future = _load()` —— 箭头函数会把
  /// Future 作为返回值交出去，而 setState 的回调必须同步返回 void，
  /// 否则框架会抛 "setState() callback argument returned a Future"，
  /// 状态更新整段失效（表现就是搜索框输入后列表纹丝不动）。
  void _reload() {
    final next = _load();
    setState(() {
      _future = next;
    });
  }

  /// 添加图书：升起底部抽屉，列出全部入库方式。
  ///
  /// 抽屉自己负责写入与成功提示；这里只负责「回来后刷新列表」。
  /// 不在这里做插入，是因为能加书进来的路径有七条（手填 / 截图 / 拍照 /
  /// 渠道同步 / 进度同步 / CSV / Goodreads / 书库搜索），
  /// 把插入逻辑摊在这一层会让每条路径各写一遍刷新。
  Future<void> _addBook() async {
    await showAddBookSheet(context);
    // 无条件重查：抽屉里可能加了好几本才关，也可能一本没加。
    // 一次 SQLite 查询远比漏刷一个新入库的书便宜。
    if (mounted) _reload();
  }


  /// 桌面拖放导入：拖 .csv 书单到书架即可导入（与抽屉 CSV 同解析/同确认）。
  /// 备份 JSON 不在这里恢复——覆盖恢复是破坏性操作，必须走设置页的
  /// 明确流程，不能靠一次拖放触发。
  Future<void> _onDrop(DropDoneDetails details) async {
    final csvFiles = details.files
        .where((f) => f.path.toLowerCase().endsWith('.csv'))
        .toList();
    if (csvFiles.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(S.of(context).dropUnsupported)));
      }
      return;
    }
    for (final f in csvFiles) {
      final content = await File(f.path).readAsString();
      final books = parseBooksCsv(content);
      if (!mounted) return;
      if (books == null || books.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(appLoc.s_a9fe3793)));
        continue;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(appLoc.s_d4b7c3c7(length: books.length)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel)),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(MaterialLocalizations.of(ctx).okButtonLabel)),
          ],
        ),
      );
      if (ok != true || !mounted) continue;
      final result =
          await ref.read(importManagerProvider).commit(books);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(appLoc.s_c4f36bd6(
              added: result.added,
              duplicated: result.duplicated,
              failed: result.failed > 0
                  ? appLoc.s_acd7a061(failed: result.failed)
                  : ''))));
      _reload();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<List<Book>> _load() {
    return ref.read(bookServiceProvider).listAll(BookQuery(
          status: _status,
          source: _source,
          category: _category,
          tag: _tag,
          keyword: _keyword.isEmpty ? null : _keyword,
          orderBy: _sort.orderBy,
        ));
  }

  bool get _hasFilter =>
      _status != null || _source != null || _category != null || _tag != null;

  @override
  Widget build(BuildContext context) {
    final autoShelveNotice = ref.watch(autoShelveNoticeProvider);
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        unawaited(_onDrop(details));
      },
      child: Stack(children: [
        _scaffold(context, autoShelveNotice),
        if (_dragging)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                color: Theme.of(context)
                    .colorScheme
                    .primary
                    .withOpacity(0.12),
                alignment: Alignment.center,
                child: Text(S.of(context).dropCsvHint,
                    style: Theme.of(context).textTheme.titleMedium),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _scaffold(BuildContext context, AutoShelveNotice? autoShelveNotice) {
    return Scaffold(
      appBar: AppBar(
        title:  Text(appLoc.s_296fc9b4),
        actions: [
          // 这里是**全部**入库方式的唯一入口：点开是底部抽屉，里面既有
          // 手动填写，也有截图 / 拍照 / 渠道同步 / CSV / 公开书库搜索。
          // 所以 tooltip 用中性的「添加图书」，不再叫「手动添加图书」——
          // 后者会让只用截图的用户以为这个按钮跟他无关。
          IconButton(
            tooltip: appLoc.addBookSheetTitle,
            icon: const Icon(Icons.add),
            onPressed: _addBook,
          ),
          PopupMenuButton<ShelfSort>(
            tooltip: appLoc.s_a444b428,
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: (v) {
              _sort = v;
              _reload();
            },
            itemBuilder: (_) => ShelfSort.values
                .map((s) => PopupMenuItem(value: s, child: Text(s.label)))
                .toList(),
          ),
          IconButton(
            tooltip: _grid ? appLoc.s_fa0a5cdd : appLoc.s_cb4a4231,
            icon: Icon(_grid ? Icons.view_list_outlined : Icons.grid_view_outlined),
            onPressed: () => setState(() => _grid = !_grid),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: appLoc.s_78966c42,
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                filled: true,
              ),
              onChanged: (v) {
                _keyword = v.trim();
                _reload();
              },
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          // 自动搁置提示条：本轮挪走了几本，提供撤销。
          // 放在书架页顶部——被挪走的书就出现在这里，用户最该看到。
          if (autoShelveNotice != null)
            AutoShelveNoticeBanner(
              message: autoShelveNotice.message,
              onUndo: () {
                final ids = autoShelveNotice.movedIds;
                unawaited(undoAutoShelve(ref, ids));
                _reload();
              },
              onDismiss: () =>
                  ref.read(autoShelveNoticeProvider.notifier).state = null,
            ),
          _buildFilters(),
          const Divider(height: 1),
          Expanded(
            child: FutureBuilder<List<Book>>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                final books = snap.data ?? [];
                if (books.isEmpty) {
                  return Center(
                    child: Text(_hasFilter ? appLoc.s_8ed41c6c : appLoc.s_bd33274a),
                  );
                }
                return Column(
                  children: [
                    _summary(books),
                    Expanded(
                      child: _grid ? _gridView(books) : _listView(books),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _summary(List<Book> books) {
    final cs = Theme.of(context).colorScheme;
    final reading = books.where((b) => b.status == BookStatus.reading).length;
    final finished = books.where((b) => b.status == BookStatus.finished).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          Text(appLoc.s_0cd6d0f8(length: books.length),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(width: 10),
          Text(appLoc.s_ff7e02df(reading: reading, finished: finished),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          const Spacer(),
          Text(_sort.label,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _gridView(List<Book> books) {
    return LayoutBuilder(
      builder: (context, c) {
        // 按可用宽度决定列数：手机上通常 3 列，平板上自动变多，
        // 写死列数在窄屏上封面会小到看不清书名
        // 上限 12：桌面宽屏下网格吃满宽度；手机宽度下公式本身
        // 给不出超过 6 列，移动端行为与之前一致。
        final columns = (c.maxWidth / 116).floor().clamp(2, 12);
        const gap = 10.0;
        const pad = 12.0;
        final cellW = (c.maxWidth - pad * 2 - gap * (columns - 1)) / columns;
        // 封面按 3:4 预留给文字块固定高度，剩余空间由封面自己消化——
        // 直接算一个固定比例会在窄屏上把书名挤出去
        final ratio = cellW / (cellW * 1.42 + 50);

        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(pad, 4, pad, 20),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: 14,
            childAspectRatio: ratio,
          ),
          itemCount: books.length,
          itemBuilder: (context, i) => _GridCell(
            book: books[i],
            onTap: () => _open(books[i]),
            onLongPress: () => _confirmDelete(books[i]),
          ),
        );
      },
    );
  }

  Widget _listView(List<Book> books) {
    // 列表行在桌面宽屏上拉满会让标题与状态离得太远，限宽居中；
    // 窄屏下约束不生效，行为不变。
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: ListView.separated(
      itemCount: books.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, i) => _BookTile(
            book: books[i],
            onTap: () => _open(books[i]),
            onLongPress: () => _confirmDelete(books[i]),
          ),
        ),
      ),
    );
  }

  /// 删除一本书（长按入口）。
  ///
  /// 为什么书架页也要有：清理一批误导入的书时，逐本点进详情页再删要
  /// 点两下 × N 本。长按是列表类界面约定俗成的「更多操作」手势。
  ///
  /// 仍然要确认：删掉的是书 + 笔记 + 记录，没有回收站。
  Future<void> _confirmDelete(Book book) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(appLoc.s_3e8f5b26(title: book.title)),
        content: Text(appLoc.s_7d4c2e91),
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
    await ref.read(bookServiceProvider).delete(book.id);
    if (!mounted) return;
    _reload();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(appLoc.s_1f6a8d37(title: book.title))),
    );
  }

  Future<void> _open(Book book) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => BookDetailPage(bookId: book.id)),
    );
    // 详情页可能改了状态/评分，返回后重查
    _reload();
  }

  Widget _buildFilters() {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          _chip(appLoc.s_68022ee7, !_hasFilter, () {
            _status = null;
            _source = null;
            _category = null;
            _tag = null;
            _reload();
          }),
          ...BookStatus.values.map((s) => _chip(
                s.label,
                _status == s,
                () {
                  _status = _status == s ? null : s;
                  _reload();
                },
              )),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: Icon(
                _source != null || _category != null || _tag != null
                    ? Icons.filter_alt
                    : Icons.filter_alt_outlined,
                size: 16,
              ),
              label: Text(
                _filterLabel,
                style: const TextStyle(fontSize: 13),
              ),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onPressed: _openFilterSheet,
            ),
          ),
        ],
      ),
    );
  }

  /// 筛选按钮上显示什么。
  ///
  /// 同时选了多个维度时只显示一个——按钮就那么大，全塞进去必然截断。
  /// 优先级按「哪个更具体」排：标签 > 分类 > 来源。
  String get _filterLabel {
    if (_tag != null) return '#${_tag!}';
    if (_category != null) return categoryLabel(_category!);
    if (_source != null) return BookSource.fromString(_source!.name).label;
    return appLoc.s_542b67cc;
  }

  /// 来源与分类放到弹层里：品类有 20 个、平台有 7 个，
  /// 全铺在顶部横向条里会把状态筛选挤没
  ///
  /// 布局是血泪：三组 chip 的真实高度远超底部弹层的默认上限（约屏高的
  /// 9/16），Column 直接溢出——真机上「重置/确定」被裁到屏幕外（截图里
  /// 弹层正好切在分类区中间），点完 chip 只能下滑关掉，筛选从来没生效过。
  /// 修复：isScrollControlled 放开高度上限；chip 组放进单个滚动区
  /// （Flexible + SingleChildScrollView），按钮钉在滚动区外面，任何
  /// 内容高度下都可见可点。分类和标签不再各自持有一份内嵌滚动——
  /// 嵌套滚动手势会被内层吞掉，外层永远滚不动。
  Future<void> _openFilterSheet() async {
    final repo = ref.read(repoProvider);
    final categoryRows = await repo.categoryDistribution();
    final tags = await repo.tagDistribution();
    if (!mounted) return;

    // 分类条目按生效词表的顺序排（与分类管理、编辑页下拉同一个顺序），
    // 数量只决定这一项要不要出现。库里残留的词表外历史值（老版本导入、
    // 手改数据）补在末尾按数量降序——凭空消失比排在后面更让人困惑。
    final counts = <String, int>{
      for (final c in categoryRows)
        if (c['name'] is String) c['name'] as String: (c['c'] as int?) ?? 0,
    };
    final categoryItems = <Map<String, dynamic>>[
      for (final name in categoryVocabulary.active)
        if (counts.remove(name) case final c? when c > 0) {'name': name, 'c': c},
      // 词表外现存值（含「未分类」——它不在词表里但 COALESCE 会算出来）
      for (final e in counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value)))
        if (e.value > 0) {'name': e.key, 'c': e.value},
    ];

    var source = _source;
    var category = _category;
    var tag = _tag;

    final applied = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(appLoc.s_ec977df0,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text(appLoc.s_68022ee7,
                          style: const TextStyle(fontSize: 12)),
                      selected: source == null,
                      onSelected: (_) => setSheet(() => source = null),
                    ),
                    ...BookSource.values.map((s) => ChoiceChip(
                          label: Text(s.label, style: const TextStyle(fontSize: 12)),
                          selected: source == s,
                          onSelected: (_) =>
                              setSheet(() => source = source == s ? null : s),
                        )),
                  ],
                ),
                const SizedBox(height: 16),
                Text(appLoc.s_b32f0afe,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (categoryItems.isEmpty)
                          Text(appLoc.s_9fe34cff,
                              style: const TextStyle(fontSize: 12))
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ChoiceChip(
                                label: Text(appLoc.s_68022ee7,
                                    style: const TextStyle(fontSize: 12)),
                                selected: category == null,
                                onSelected: (_) => setSheet(() => category = null),
                              ),
                              ...categoryItems.map((c) => ChoiceChip(
                                    label: Text(
                                      '${categoryLabel(c['name'] as String)} ${c['c']}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    selected: category == c['name'],
                                    onSelected: (_) => setSheet(() => category =
                                        category == c['name'] ? null : c['name'] as String),
                                  )),
                            ],
                          ),
                        const SizedBox(height: 16),
                        Text(appLoc.s_2f9d1a4b,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 8),
                        if (tags.isEmpty)
                          Text(appLoc.s_5c7e3d81,
                              style: const TextStyle(fontSize: 12))
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ChoiceChip(
                                label: Text(appLoc.s_68022ee7,
                                    style: const TextStyle(fontSize: 12)),
                                selected: tag == null,
                                onSelected: (_) => setSheet(() => tag = null),
                              ),
                              ...tags.map((t) => ChoiceChip(
                                    label: Text(
                                      '#${t['name']} ${t['c']}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    selected: tag == t['name'],
                                    onSelected: (_) => setSheet(() =>
                                        tag = tag == t['name'] ? null : t['name'] as String),
                                  )),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => setSheet(() {
                          source = null;
                          category = null;
                          tag = null;
                        }),
                        child: Text(appLoc.s_50d471b2),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(appLoc.s_fe93ef35),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (applied == true) {
      _source = source;
      _category = category;
      _tag = tag;
      _reload();
    }
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(label, style: const TextStyle(fontSize: 13)),
        selected: selected,
        onSelected: (_) => onTap(),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

/* ------------------------------ 封面 ------------------------------ */

// 封面实现已抽到 ui/book_cover.dart（BookCover）。书架与详情页原本
// 各写了一份，且都只判 coverUrl，导致用户选的本地封面永远显示不出来。
// 现在两处共用一套「本地 > 远程 > 占位」的优先级与降级链。

/// 网格单元：封面 + 进度角标 + 书名
class _GridCell extends StatelessWidget {
  final Book book;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _GridCell({required this.book, required this.onTap, this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final progress = book.progressPercent;
    final showBadge = book.status == BookStatus.reading ||
        book.status == BookStatus.finished;

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                BookCover(book: book),                if (showBadge)
                  Positioned(
                    left: 0,
                    bottom: 0,
                    right: 0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.55),
                        borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(6)),
                      ),
                      child: Text(
                        book.status == BookStatus.finished
                            ? appLoc.s_44c14529
                            : '${progress.toStringAsFixed(progress < 10 ? 1 : 0)}%',
                        style: const TextStyle(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ),
                // 借阅角标：借来的书和「什么时候该还」是用户必须一眼看到的，
                // 埋在详情页里等于没有提醒
                if (book.isBorrowed)
                  Positioned(
                    right: 3,
                    bottom: 3,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: cs.tertiaryContainer.withOpacity(0.92),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Icon(Icons.local_library_outlined,
                          size: 11, color: cs.onTertiaryContainer),
                    ),
                  ),
                if (book.rating > 0)
                  Positioned(
                    right: 3,
                    top: 3,
                    child: Container(
                      padding:                          const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        book.rating.toStringAsFixed(1),
                        style: const TextStyle(color: Colors.white, fontSize: 9),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 30,
            child: Text(
              book.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, height: 1.25),
            ),
          ),
          SizedBox(
            height: 14,
            child: Text(
              book.authors.isEmpty ? book.status.label : book.authors.first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// 列表单元
class _BookTile extends StatelessWidget {
  final Book book;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _BookTile(
      {required this.book, required this.onTap, this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      onTap: onTap,
      onLongPress: onLongPress,
      leading: SizedBox(
        width: 40,
        height: 56,
        child: BookCover(book: book, radius: 4),
      ),
      title: Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              if (book.authors.isNotEmpty) book.authors.join(appLoc.s_f5d99c16),
              if (book.publisher != null) book.publisher!,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              _badge(context, book.status.label, cs.primaryContainer, cs.onPrimaryContainer),
              const SizedBox(width: 6),
              _badge(context, book.source.label, cs.surfaceContainerHighest, cs.onSurfaceVariant),
              if (book.categoryPrimary != null) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: _badge(context, categoryLabel(book.categoryPrimary!),
                        cs.secondaryContainer,
                      cs.onSecondaryContainer),
                ),
              ],
              if (book.daysUntilDue != null && book.daysUntilDue! <= 3) ...[
                const SizedBox(width: 6),
                _badge(context, appLoc.s_9380d869(daysUntilDue: book.daysUntilDue), cs.errorContainer, cs.onErrorContainer),
              ],
            ],
          ),
          if (book.status == BookStatus.reading) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: (book.progressPercent / 100).clamp(0.0, 1.0),
              minHeight: 3,
            ),
          ],
        ],
      ),
      trailing: book.rating > 0
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.star, size: 14, color: Colors.amber),
                const SizedBox(width: 2),
                Text(book.rating.toStringAsFixed(1),
                    style: const TextStyle(fontSize: 12)),
              ],
            )
          : null,
    );
  }

  Widget _badge(BuildContext context, String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
      child: Text(text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: fg)),
    );
  }
}
