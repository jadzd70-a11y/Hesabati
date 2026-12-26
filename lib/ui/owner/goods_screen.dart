import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/goods_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'goods_detail_screen.dart';
import 'goods_forms.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';

/// صفحة السلع والمخزون — تنقّل بالأصناف: بطاقات أصناف بصورها وعدد سلعها،
/// إدارة كاملة للأصناف (إضافة/تعديل/حذف/نقل)، بحث وتصفية، وإحصائيات أسفل الصفحة.
class OwnerGoodsScreen extends StatefulWidget {
  final DatabaseService service;
  final String? ownerUid;
  final VoidCallback? onDashboard;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onDataChanged;

  const OwnerGoodsScreen({
    super.key,
    required this.service,
    required this.ownerUid,
    this.onDashboard,
    this.onOpenSettings,
    this.onDataChanged,
  });

  @override
  State<OwnerGoodsScreen> createState() => OwnerGoodsScreenState();
}

class OwnerGoodsScreenState extends State<OwnerGoodsScreen> {
  late GoodsRepository _repo;
  final _search = TextEditingController();

  List<GoodsItem> _items = const <GoodsItem>[];
  Map<String, String> _mainImages = const <String, String>{};
  List<GoodsCategoryNode> _tree = const <GoodsCategoryNode>[];
  Map<String, int> _counts = const <String, int>{};
  List<String> _path = const <String>[];
  GoodsStats _stats = GoodsStats.empty;
  num _salesValue = 0;
  bool _loading = true;
  _StockFilter _filter = _StockFilter.all;
  String? _error;
  int _seq = 0;

  bool get _allowed => widget.ownerUid != null && widget.ownerUid!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _repo = GoodsRepository(widget.service, ownerUid: widget.ownerUid);
    _load();
  }

  @override
  void didUpdateWidget(covariant OwnerGoodsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ownerUid != widget.ownerUid) {
      _repo = GoodsRepository(widget.service, ownerUid: widget.ownerUid);
      _load();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> reloadPublic() => _load();

  String? get _currentCategory => _path.isEmpty ? null : _path.last;

  GoodsCategoryNode? get _currentNode {
    final uuid = _currentCategory;
    if (uuid == null) return null;
    for (final node in flattenCategories(_tree)) {
      if (node.uuid == uuid) return node;
    }
    return null;
  }

  Future<void> _load() async {
    if (!_allowed) {
      setState(() {
        _loading = false;
        _items = const <GoodsItem>[];
        _stats = GoodsStats.empty;
      });
      return;
    }
    final seq = ++_seq;
    try {
      final items = await _repo.list(
        query: _search.text,
        categoryUuid: _currentCategory,
        onlyLow: _filter == _StockFilter.low,
        onlyOut: _filter == _StockFilter.out,
      );
      final stats = await _repo.stats();
      final all = await _repo.list();
      final counts = await _repo.itemCounts();
      final images = <String, String>{};
      for (final item in items) {
        final main = item.mainImageUuid;
        if (main == null || main.isEmpty) continue;
        final list = await _repo.images(item.uuid);
        for (final img in list) {
          if (img.uuid == main && img.dataB64.isNotEmpty) images[item.uuid] = img.dataB64;
        }
      }
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = items;
        _stats = stats;
        _counts = counts;
        _salesValue = all.fold<num>(0, (sum, g) => sum + g.salePrice * g.qty);
        _mainImages = images;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
      return;
    }
    await _loadCategories(seq);
  }

  Future<void> _loadCategories(int seq) async {
    try {
      await _repo.ensureDefaultCategories();
      final tree = await _repo.categoryTree();
      if (!mounted || seq != _seq) return;
      setState(() => _tree = tree);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  int _subtreeCount(String uuid) {
    var total = 0;
    for (final node in flattenCategories(_tree)) {
      if (node.uuid == uuid || _isUnder(node.uuid, uuid)) {
        total += _counts[node.uuid] ?? 0;
      }
    }
    return total;
  }

  bool _isUnder(String uuid, String ancestor) {
    String? current = uuid;
    var guard = 0;
    while (current != null && current.isNotEmpty && guard < 12) {
      if (current == ancestor) return true;
      String? next;
      for (final node in flattenCategories(_tree)) {
        if (node.uuid == current) next = node.category.parentUuid;
      }
      current = next;
      guard++;
    }
    return false;
  }

  List<GoodsCategoryNode> get _visibleCategories {
    final flat = flattenCategories(_tree);
    final parent = _currentCategory ?? '';
    return <GoodsCategoryNode>[
      for (final node in flat)
        if (node.category.parentUuid == parent) node,
    ];
  }

  Future<void> _openForm({GoodsItem? item}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GoodsFormSheet(repo: _repo, item: item, tree: _tree),
    );
    if (saved == true) {
      await _load();
      widget.onDataChanged?.call();
    }
  }

  Future<void> _openCategories() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GoodsCategoriesSheet(repo: _repo),
    );
    if (changed == true) {
      await _load();
      widget.onDataChanged?.call();
    }
  }

  Future<void> _openSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _GoodsSettingsSheet(
        onOpenCategories: () async {
          Navigator.of(context).pop();
          await _openCategories();
        },
        onOpenAppSettings: widget.onOpenSettings,
      ),
    );
  }

  Future<void> _openDetails(GoodsItem item) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => GoodsDetailScreen(repo: _repo, item: item)),
    );
    if (changed == true) {
      await _load();
      widget.onDataChanged?.call();
    }
  }

  Future<void> _delete(GoodsItem item) async {
    final ok = await ownerConfirm(
      context,
      '${OS.deleteProduct}: ${item.name}\n${OS.deleteConfirm}',
    );
    if (!ok) return;
    try {
      await _repo.deleteItem(item.uuid);
      await _load();
      widget.onDataChanged?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  void _enter(GoodsCategoryNode node) {
    setState(() {
      _path = <String>[..._path, node.uuid];
      _search.clear();
    });
    _load();
  }

  void _jumpTo(int index) {
    setState(() {
      _path = _path.take(index).toList(growable: false);
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Scaffold(
      backgroundColor: appBg(c),
      body: Column(
        children: <Widget>[
          OwnerPageHeader(
            title: OS.goodsTitle,
            icon: Icons.inventory_2_rounded,
            onMenu: widget.onDashboard,
            menuTooltip: ot('لوحة القيادة', 'Tableau de bord'),
            action: IconButton(
              tooltip: ot('إعدادات السلع', 'Paramètres'),
              onPressed: _openSettings,
              icon: const Icon(Icons.settings_rounded, color: kGoldLight, size: 22),
            ),
          ),
          Expanded(
            child: !_allowed
                ? EmptyState(icon: Icons.lock_outline_rounded, message: OS.ownerOnly)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                      children: <Widget>[
                        _searchBar(c),
                        const SizedBox(height: 10),
                        _actionsRow(c),
                        const SizedBox(height: 10),
                        if (_path.isNotEmpty) ...<Widget>[
                          _breadcrumb(c),
                          const SizedBox(height: 8),
                        ],
                        _filterChips(c),
                        const SizedBox(height: 10),
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(_error!,
                                style: TextStyle(color: appBad(c), fontSize: 12)),
                          ),
                        if (_loading)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else ...<Widget>[
                          if (_search.text.trim().isEmpty && _visibleCategories.isNotEmpty) ...<Widget>[
                            Row(
                              children: <Widget>[
                                Icon(Icons.grid_view_rounded, size: 14, color: appGold(c)),
                                const SizedBox(width: 5),
                                Text(
                                  ot('الأصناف', 'Catégories'),
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w900,
                                      color: appText(c)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            _categoriesGrid(c),
                            const SizedBox(height: 12),
                          ],
                          if (_items.isEmpty)
                            EmptyState(
                              icon: Icons.inventory_2_outlined,
                              message: _search.text.trim().isEmpty
                                  ? ot('لا سلع في هذا الصنف بعد', 'Aucun article ici')
                                  : OS.noResults,
                            )
                          else ...<Widget>[
                            Row(
                              children: <Widget>[
                                Icon(Icons.inventory_2_rounded, size: 14, color: appGold(c)),
                                const SizedBox(width: 5),
                                Text(
                                  ot('السلع', 'Articles'),
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w900,
                                      color: appText(c)),
                                ),
                                const Spacer(),
                                Text(
                                  '${_items.length}',
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                      color: appMuted(c)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            GridView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              padding: EdgeInsets.zero,
                              itemCount: _items.length,
                              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisSpacing: 10,
                                crossAxisSpacing: 10,
                                childAspectRatio: 0.68,
                              ),
                              itemBuilder: (_, i) => _productCard(c, _items[i]),
                            ),
                          ],
                          const SizedBox(height: 12),
                          _statsCard(c),
                          const SizedBox(height: 12),
                          PrimaryButton(
                            label: OS.addProduct,
                            icon: Icons.add_box_rounded,
                            onPressed: () => _openForm(),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _searchBar(BuildContext c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: appGoldHairline(c), width: 1.2),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.search_rounded, size: 20, color: appMuted(c)),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              style: TextStyle(fontSize: 12.5, color: appText(c), fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                hintText: ot('ابحث عن سلعة أو صنف...', 'Rechercher...'),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onChanged: (_) => _load(),
            ),
          ),
          if (_search.text.isNotEmpty)
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: () {
                _search.clear();
                _load();
              },
              icon: Icon(Icons.close_rounded, size: 18, color: appMuted(c)),
            ),
        ],
      ),
    );
  }

  Widget _actionsRow(BuildContext c) {
    return Row(
      children: <Widget>[
        Expanded(
          child: GestureDetector(
            onTap: () async {
              final uuid = await showModalBottomSheet<String>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => CategoryPickerSheet(
                  tree: _tree,
                  title: ot('جميع الأصناف', 'Toutes les catégories'),
                ),
              );
              if (uuid == null) return;
              final chain = <String>[];
              String? current = uuid;
              var guard = 0;
              while (current != null && current.isNotEmpty && guard < 12) {
                chain.insert(0, current);
                String? next;
                for (final node in flattenCategories(_tree)) {
                  if (node.uuid == current) next = node.category.parentUuid;
                }
                current = next;
                guard++;
              }
              setState(() => _path = chain);
              await _load();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                color: appSurface(c),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: appBorder(c)),
              ),
              child: Row(
                children: <Widget>[
                  Icon(Icons.filter_list_rounded, size: 17, color: appGold(c)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _currentNode?.name ?? ot('جميع الأصناف', 'Toutes les catégories'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                          color: appText(c)),
                    ),
                  ),
                  Icon(Icons.expand_more_rounded, size: 18, color: appMuted(c)),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: _openCategories,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: appEmerald(c),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: appGold(c), width: 1.2),
            ),
            child: Row(
              children: <Widget>[
                const Icon(Icons.add_rounded, size: 17, color: kGoldLight),
                const SizedBox(width: 4),
                Text(
                  ot('إدارة الأصناف', 'Gérer'),
                  style: const TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w900, color: kGoldLight),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _breadcrumb(BuildContext c) {
    final flat = flattenCategories(_tree);
    final crumbs = <Widget>[
      GestureDetector(
        onTap: () => _jumpTo(0),
        child: Text(
          ot('الكل', 'Tout'),
          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900, color: appGold(c)),
        ),
      ),
    ];
    for (var i = 0; i < _path.length; i++) {
      final index = i + 1;
      String name = '';
      for (final node in flat) {
        if (node.uuid == _path[i]) name = node.name;
      }
      crumbs.add(Icon(Icons.chevron_left_rounded, size: 14, color: appMuted(c)));
      crumbs.add(
        GestureDetector(
          onTap: () => _jumpTo(index),
          child: Text(
            name,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: index == _path.length ? appText(c) : appMuted(c),
            ),
          ),
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: crumbs),
    );
  }

  Widget _filterChips(BuildContext c) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          OwnerChip(
            label: ot('الكل', 'Tout'),
            active: _filter == _StockFilter.all,
            onTap: () {
              setState(() => _filter = _StockFilter.all);
              _load();
            },
          ),
          const SizedBox(width: 6),
          OwnerChip(
            label: OS.lowStock,
            active: _filter == _StockFilter.low,
            onTap: () {
              setState(() => _filter = _StockFilter.low);
              _load();
            },
          ),
          const SizedBox(width: 6),
          OwnerChip(
            label: OS.outOfStock,
            active: _filter == _StockFilter.out,
            onTap: () {
              setState(() => _filter = _StockFilter.out);
              _load();
            },
          ),
        ],
      ),
    );
  }

  Widget _categoriesGrid(BuildContext c) {
    final nodes = _visibleCategories;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      itemCount: nodes.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 0.82,
      ),
      itemBuilder: (_, i) => _categoryCard(c, nodes[i]),
    );
  }

  /// عدد السلع في الصنف وكل فروعه الفرعية (بلا تكرار).
  int _nodeTotal(GoodsCategoryNode node) {
    var total = _counts[node.uuid] ?? 0;
    for (final child in node.children) {
      total += _nodeTotal(child);
    }
    return total;
  }

  Widget _categoryCard(BuildContext c, GoodsCategoryNode node) {
    final direct = _counts[node.uuid] ?? 0;
    final total = node.children.isEmpty ? direct : _nodeTotal(node);
    return GestureDetector(
      onTap: () => _enter(node),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: appSurface(c),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: appBorder(c)),
          boxShadow: appShadowList(c),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Container(
                color: appSurfaceHigh(c),
                padding: const EdgeInsets.all(8),
                child: Center(
                  child: node.imageB64.isEmpty
                      ? Icon(
                          node.isRoot ? Icons.folder_rounded : Icons.subdirectory_arrow_left_rounded,
                          size: 30,
                          color: appGold(c),
                        )
                      : _image(node.imageB64),
                ),
              ),
            ),
            Container(
              color: nightOf(c) ? const Color(0xFF0B3A2C) : appEmerald(c),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 9.5, fontWeight: FontWeight.w900, color: kGoldLight),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: <Widget>[
                      Text(
                        node.children.isEmpty
                            ? '$total ${ot('سلعة', 'art.')}'
                            : '$total ${ot('سلعة', 'art.')}',
                        style: const TextStyle(
                            fontSize: 8, fontWeight: FontWeight.w700, color: kWhite),
                      ),
                      const Spacer(),
                      const Icon(Icons.chevron_left_rounded, size: 12, color: kGoldLight),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _image(String b64) {
    try {
      return Image.memory(
        Uint8List.fromList(base64Decode(b64)),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => Icon(Icons.broken_image_outlined,
            size: 24, color: appMuted(context)),
      );
    } catch (_) {
      return Icon(Icons.broken_image_outlined, size: 24, color: appMuted(context));
    }
  }

  Widget _statsCard(BuildContext c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appGoldHairline(c)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.bar_chart_rounded, size: 16, color: appGold(c)),
              const SizedBox(width: 6),
              Text(
                ot('إحصائيات المخزون', 'Statistiques du stock'),
                style: TextStyle(
                    fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _stat(
                  c,
                  icon: Icons.inventory_2_rounded,
                  color: appEmerald(c),
                  value: fmtInt(_stats.products),
                  label: ot('عدد السلع', 'Articles'),
                ),
              ),
              _divider(c),
              Expanded(
                child: _stat(
                  c,
                  icon: Icons.savings_rounded,
                  color: appGold(c),
                  value: fmtMoney(_stats.stockValue),
                  label: ot('قيمة المخزون', 'Valeur'),
                ),
              ),
              _divider(c),
              Expanded(
                child: _stat(
                  c,
                  icon: Icons.bolt_rounded,
                  color: appGold(c),
                  value: fmtInt(_stats.lowStock),
                  label: ot('سلع قليلة', 'Faible'),
                ),
              ),
              _divider(c),
              Expanded(
                child: _stat(
                  c,
                  icon: Icons.error_outline_rounded,
                  color: appBad(c),
                  value: fmtInt(_stats.outOfStock),
                  label: ot('سلع نفدت', 'Épuisé'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${ot('قيمة البيع (مرجعي)', 'Valeur vente (réf.)')}: ${ownerLtr(fmtMoney(_salesValue))}',
            style: TextStyle(fontSize: 9, color: appMuted(c)),
          ),
        ],
      ),
    );
  }

  Widget _divider(BuildContext c) => Container(
        width: 1,
        height: 32,
        color: appBorder(c),
        margin: const EdgeInsets.symmetric(horizontal: 4),
      );

  Widget _stat(
    BuildContext c, {
    required IconData icon,
    required Color color,
    required String value,
    required String label,
  }) {
    return Column(
      children: <Widget>[
        Icon(icon, size: 15, color: color),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            maxLines: 1,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: appText(c)),
          ),
        ),
        const SizedBox(height: 1),
        Text(
          label,
          maxLines: 1,
          style: TextStyle(fontSize: 8, color: appMuted(c), fontWeight: FontWeight.w700),
        ),
      ],
    );
  }

  Widget _productCard(BuildContext c, GoodsItem g) {
    final statusColor = g.isOut ? appBad(c) : (g.isLow ? appGold(c) : appGood(c));
    final thumbnail = _mainImages[g.uuid];
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _openDetails(g),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Container(
                      color: appSurfaceHigh(c),
                      child: thumbnail == null
                          ? Icon(Icons.inventory_2_outlined, size: 32, color: appMuted(c))
                          : Image.memory(
                              Uint8List.fromList(base64Decode(thumbnail)),
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => Icon(
                                  Icons.broken_image_outlined, size: 24, color: appMuted(c)),
                            ),
                    ),
                    PositionedDirectional(
                      top: 6,
                      start: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: statusColor,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          g.isOut ? OS.outOfStock : (g.isLow ? OS.lowStock : OS.available),
                          style: const TextStyle(
                              fontSize: 8.5, fontWeight: FontWeight.w900, color: kWhite),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                InkWell(
                  onTap: () => _openDetails(g),
                  child: Text(
                    g.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w900, color: appText(c)),
                  ),
                ),
                if (g.category.trim().isNotEmpty)
                  Text(
                    g.category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 8.5, fontWeight: FontWeight.w800, color: appMuted(c)),
                  ),
                const SizedBox(height: 2),
                Text(
                  fmtMoney(g.salePrice),
                  maxLines: 1,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w900, color: appEmerald(c)),
                ),
                const SizedBox(height: 3),
                Row(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${OS.qty} ${fmtInt(g.qty)}',
                        maxLines: 1,
                        style: TextStyle(
                            fontSize: 9, fontWeight: FontWeight.w900, color: statusColor),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: OwnerSoftButton(
                        label: OS.delete,
                        icon: Icons.delete_outline_rounded,
                        color: appBad(c),
                        onTap: () => _delete(g),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: OwnerSoftButton(
                        label: OS.edit,
                        icon: Icons.edit_outlined,
                        color: appGood(c),
                        onTap: () => _openForm(item: g),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _StockFilter { all, low, out }

// ══════════════════════ إعدادات صفحة السلع ══════════════════════

class _GoodsSettingsSheet extends StatelessWidget {
  final VoidCallback onOpenCategories;
  final VoidCallback? onOpenAppSettings;

  const _GoodsSettingsSheet({
    required this.onOpenCategories,
    this.onOpenAppSettings,
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: ot('إعدادات السلع', 'Paramètres des articles'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _tile(
            c,
            icon: Icons.account_tree_rounded,
            title: ot('إدارة الأصناف والفروع', 'Gérer les catégories'),
            subtitle: ot('إضافة/تعديل/حذف ونقل السلع بين الأصناف',
                'Ajouter, modifier, déplacer'),
            onTap: onOpenCategories,
          ),
          _tile(
            c,
            icon: Icons.settings_rounded,
            title: ot('إعدادات التطبيق', 'Paramètres de l\'application'),
            subtitle: ot('المظهر، اللغة، النسخ الاحتياطي', 'Thème, langue, sauvegarde'),
            onTap: onOpenAppSettings == null
                ? null
                : () {
                    Navigator.of(context).pop();
                    onOpenAppSettings!();
                  },
          ),
          const SizedBox(height: 8),
          Text(
            ot(
              'هذه الصفحة للشراء وإدارة المخزون فقط: لا تسجيل بيع ولا خصم تلقائي. '
              'الاستهلاك الوحيد من المخزون يحدث عند حفظ عملية ترقيم.',
              'Page achat et stock uniquement — la consommation vient des plaques.',
            ),
            style: TextStyle(fontSize: 10.5, color: appMuted(c), height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext c, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: appSurfaceHigh(c),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: appBorder(c)),
      ),
      child: ListTile(
        dense: true,
        onTap: onTap,
        leading: Icon(icon, size: 18, color: appEmerald(c)),
        title: Text(title,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: appText(c))),
        subtitle: Text(subtitle, style: TextStyle(fontSize: 9.5, color: appMuted(c))),
        trailing: Icon(Icons.chevron_left_rounded, size: 18, color: appMuted(c)),
      ),
    );
  }
}
