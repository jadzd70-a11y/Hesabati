import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/goods_repository.dart';
import '../../data/owner_access.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'goods_detail_screen.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';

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
  String? _filterRoot;
  String? _filterSub;
  GoodsStats _stats = GoodsStats.empty;
  num _salesValue = 0;
  bool _loading = true;
  _StockFilter _filter = _StockFilter.all;
  String? _error;
  int _seq = 0;
  bool _searchOpen = false;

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

  /// إعادة تحميل من الغلاف الرئيسي.
  Future<void> reloadPublic() => _load();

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
      // السلع أولاً كي تظهر الصفحة سريعاً، ثم شجرة التصنيفات بشكل مستقل.
      final items = await _repo.list(
        query: _search.text,
        categoryUuid: _filterSub ?? _filterRoot,
        onlyLow: _filter == _StockFilter.low,
        onlyOut: _filter == _StockFilter.out,
      );
      final stats = await _repo.stats();
      final all = await _repo.list();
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

  /// شجرة التصنيفات (تُزرع الافتراضية مرّة واحدة) — لا تُعطّل عرض السلع.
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

  /// حذف منتوج بعد تأكيد صريح (لا حذف صامت).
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

  Future<void> _openDetails(GoodsItem item) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => GoodsDetailScreen(repo: _repo, item: item),
      ),
    );
    if (changed == true) {
      await _load();
      widget.onDataChanged?.call();
    }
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
            menuTooltip: 'لوحة القيادة',
            action: IconButton(
              tooltip: OS.searchHint,
              onPressed: () => setState(() => _searchOpen = !_searchOpen),
              icon: Icon(
                _searchOpen ? Icons.close_rounded : Icons.search_rounded,
                color: kGoldLight,
                size: 23,
              ),
            ),
          ),
          Expanded(
            child: !_allowed
                ? EmptyState(icon: Icons.lock_outline_rounded, message: OS.ownerOnly)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 96),
                      children: <Widget>[
                        if (_searchOpen) ...<Widget>[
                          TextField(
                            controller: _search,
                            autofocus: true,
                            textInputAction: TextInputAction.search,
                            style: TextStyle(
                                fontSize: 13, color: appText(c), fontWeight: FontWeight.w600),
                            decoration: InputDecoration(
                              hintText: OS.searchGoodsShort,
                              prefixIcon: const Icon(Icons.search_rounded, size: 20),
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      onPressed: () {
                                        _search.clear();
                                        _load();
                                      },
                                      icon: const Icon(Icons.close_rounded, size: 18),
                                    ),
                              isDense: true,
                            ),
                            onChanged: (_) => _load(),
                          ),
                          const SizedBox(height: 10),
                        ],
                        OwnerStatsStrip(
                          items: <OwnerStatItem>[
                            OwnerStatItem(
                              icon: Icons.inventory_2_rounded,
                              color: kEmerald,
                              value: fmtInt(_stats.products),
                              label: OS.totalGoods,
                            ),
                            OwnerStatItem(
                              icon: Icons.layers_rounded,
                              color: kGold,
                              value: fmtInt(_stats.totalQty),
                              label: OS.qty,
                            ),
                            OwnerStatItem(
                              icon: Icons.savings_rounded,
                              color: kEmeraldSoft,
                              value: fmtMoney(_stats.stockValue),
                              label: OS.stockValue,
                            ),
                            OwnerStatItem(
                              icon: Icons.sell_rounded,
                              color: kGold,
                              value: fmtMoney(_salesValue),
                              label: OS.salesValue,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        _chips(c),
                        const SizedBox(height: 12),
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
                        else if (_items.isEmpty)
                          EmptyState(icon: Icons.inventory_2_outlined, message: OS.noResults)
                        else ...<Widget>[
                          GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            padding: EdgeInsets.zero,
                            itemCount: _items.length,
                            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              mainAxisSpacing: 10,
                              crossAxisSpacing: 10,
                              childAspectRatio: 0.70,
                            ),
                            itemBuilder: (_, i) => _productCard(c, _items[i]),
                          ),
                          const SizedBox(height: 12),
                          OwnerSummaryBar(
                            text: '${OS.totalGoods}: ${_stats.products} ${OS.goodsUnit}'
                                '  ·  ${OS.stockValue}: ${ownerLtr(fmtMoney(_stats.stockValue))}',
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButton: _allowed
          ? FloatingActionButton.extended(
              onPressed: _openForm,
              backgroundColor: kEmerald,
              foregroundColor: kGoldLight,
              icon: const Icon(Icons.add_rounded),
              label: Text(OS.addProduct,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
            )
          : null,
    );
  }

  Widget _chips(BuildContext c) {
    GoodsCategoryNode? selected;
    for (final node in _tree) {
      if (node.uuid == _filterRoot) selected = node;
    }
    final GoodsCategoryNode? selectedRoot = selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              OwnerChip(
                label: OS.all,
                active: _filterRoot == null && _filter == _StockFilter.all,
                onTap: () {
                  setState(() {
                    _filter = _StockFilter.all;
                    _filterRoot = null;
                    _filterSub = null;
                  });
                  _load();
                },
              ),
              for (final node in _tree)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: OwnerChip(
                    label: node.name,
                    active: _filterRoot == node.uuid,
                    onTap: () {
                      setState(() {
                        if (_filterRoot == node.uuid) {
                          _filterRoot = null;
                          _filterSub = null;
                        } else {
                          _filterRoot = node.uuid;
                          _filterSub = null;
                        }
                      });
                      _load();
                    },
                  ),
                ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 6),
                child: OwnerChip(
                  label: OS.lowStock,
                  active: _filter == _StockFilter.low,
                  onTap: () {
                    setState(() => _filter = _filter == _StockFilter.low ? _StockFilter.all : _StockFilter.low);
                    _load();
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 6),
                child: OwnerChip(
                  label: OS.outOfStock,
                  active: _filter == _StockFilter.out,
                  onTap: () {
                    setState(() => _filter = _filter == _StockFilter.out ? _StockFilter.all : _StockFilter.out);
                    _load();
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 6),
                child: OwnerChip(
                  label: ot('إدارة التصنيفات', 'Gérer les catégories'),
                  icon: Icons.account_tree_rounded,
                  active: false,
                  onTap: _openCategories,
                ),
              ),
            ],
          ),
        ),
        if (selectedRoot != null && selectedRoot.children.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: OwnerChip(
                    label: ot('الكل', 'Tout'),
                    active: _filterSub == null,
                    onTap: () {
                      setState(() => _filterSub = null);
                      _load();
                    },
                  ),
                ),
                for (final sub in selectedRoot.children)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: OwnerChip(
                      label: sub.name,
                      active: _filterSub == sub.uuid,
                      onTap: () {
                        setState(() => _filterSub = _filterSub == sub.uuid ? null : sub.uuid);
                        _load();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _openCategories() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GoodsCategoriesSheet(repo: _repo),
    );
    if (changed == true) await _load();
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
                        ? Icon(Icons.inventory_2_outlined, size: 34, color: appMuted(c))
                        : Image.memory(
                            Uint8List.fromList(_decode(thumbnail)),
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) => Icon(
                                Icons.broken_image_outlined, size: 26, color: appMuted(c)),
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
            padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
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
                if (g.category.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 1),
                  Text(
                    g.category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 8.5, fontWeight: FontWeight.w800, color: appMuted(c)),
                  ),
                ],
                const SizedBox(height: 3),
                Text(
                  fmtMoney(g.salePrice),
                  maxLines: 1,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w900, color: appEmerald(c)),
                ),
                const SizedBox(height: 3),
                Row(
                  children: <Widget>[
                    Icon(Icons.calendar_month_rounded, size: 11, color: appMuted(c)),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        g.createdAt.isEmpty
                            ? '—'
                            : (g.createdAt.length >= 10
                                ? g.createdAt.substring(0, 10)
                                : g.createdAt),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(fontSize: 9.5, color: appMuted(c)),
                      ),
                    ),
                    const SizedBox(width: 4),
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
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            color: statusColor),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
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
                    const SizedBox(width: 6),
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

  static List<int> _decode(String b64) {
    try {
      return base64Decode(b64);
    } catch (_) {
      return const <int>[];
    }
  }
}

enum _StockFilter { all, low, out }

// ══════════════════════════ نموذج المنتوج ══════════════════════════

class GoodsFormSheet extends StatefulWidget {
  final GoodsRepository repo;
  final GoodsItem? item;
  final List<GoodsCategoryNode> tree;
  const GoodsFormSheet({super.key, required this.repo, this.item, this.tree = const <GoodsCategoryNode>[]});

  @override
  State<GoodsFormSheet> createState() => _GoodsFormSheetState();
}

class _GoodsFormSheetState extends State<GoodsFormSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _supplier;
  late List<GoodsCategoryNode> _tree;
  String? _rootUuid;
  String? _subUuid;
  late final TextEditingController _purchase;
  late final TextEditingController _sale;
  late final TextEditingController _qty;
  late final TextEditingController _low;
  late final TextEditingController _purchaseDate;
  late final TextEditingController _desc;
  late final TextEditingController _notes;
  final List<GoodsImageInput> _newImages = <GoodsImageInput>[];
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final it = widget.item;
    _name = TextEditingController(text: it?.name ?? '');
    _supplier = TextEditingController(text: it?.supplier ?? '');
    _tree = widget.tree;
    _purchase = TextEditingController(text: it == null ? '' : it.purchasePrice.toStringAsFixed(2));
    _sale = TextEditingController(text: it == null ? '' : it.salePrice.toStringAsFixed(2));
    _qty = TextEditingController(text: it == null ? '' : fmtNumber(it.qty));
    _low = TextEditingController(text: it == null ? '1' : fmtNumber(it.lowStock));
    _purchaseDate = TextEditingController(text: isoDate(DateTime.now()));
    _desc = TextEditingController(text: it?.description ?? '');
    _notes = TextEditingController(text: it?.notes ?? '');
    _initCategory();
    if (_tree.isEmpty) _loadTree();
  }

  /// تحديد التصنيف المختار مسبقاً (تعديل منتوج موجود).
  void _initCategory() {
    final it = widget.item;
    final uuid = it?.categoryUuid ?? '';
    if (uuid.isEmpty) return;
    for (final node in _tree) {
      if (node.uuid == uuid) {
        _rootUuid = node.uuid;
        return;
      }
      for (final sub in node.children) {
        if (sub.uuid == uuid) {
          _rootUuid = node.uuid;
          _subUuid = sub.uuid;
          return;
        }
      }
    }
  }

  Future<void> _loadTree() async {
    try {
      await widget.repo.ensureDefaultCategories();
      final tree = await widget.repo.categoryTree();
      if (!mounted) return;
      setState(() {
        _tree = tree;
        _initCategory();
      });
    } catch (_) {
      // التصنيفات اختيارية — لا تُعطّل حفظ المنتوج.
    }
  }

  String get _categoryName {
    for (final node in _tree) {
      for (final sub in node.children) {
        if (sub.uuid == _subUuid) return sub.name;
      }
      if (node.uuid == _rootUuid) return node.name;
    }
    return widget.item?.category ?? '';
  }

  @override
  void dispose() {
    _name.dispose();
    _supplier.dispose();
    _purchase.dispose();
    _sale.dispose();
    _qty.dispose();
    _low.dispose();
    _purchaseDate.dispose();
    _desc.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickImages() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.image);
      if (result.isEmpty) return;
      final picked = <GoodsImageInput>[];
      for (final f in result) {
        final path = f.path;
        if (path == null) continue;
        final bytes = await File(path).readAsBytes();
        if (bytes.length > GoodsRepository.maxImageBytes) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${f.name}: ${ot('أكبر من 2 ميغابايت', 'dépasse 2 Mo')}')),
          );
          continue;
        }
        picked.add(GoodsImageInput(bytes: bytes));
      }
      if (!mounted) return;
      setState(() => _newImages.addAll(picked));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final draft = GoodsDraft(
        name: _name.text.trim(),
        category: _categoryName,
        categoryUuid: _subUuid ?? _rootUuid ?? '',
        supplier: _supplier.text.trim(),
        purchasePrice: parseAmount(_purchase.text) ?? 0,
        salePrice: parseAmount(_sale.text) ?? 0,
        qty: parseAmount(_qty.text) ?? 0,
        lowStock: parseAmount(_low.text) ?? 0,
        description: _desc.text,
        notes: _notes.text,
        purchaseDate: widget.item == null ? _purchaseDate.text.trim() : '',
      );
      final String uuid;
      if (widget.item == null) {
        uuid = await widget.repo.createItem(draft, images: _newImages);
      } else {
        uuid = widget.item!.uuid;
        await widget.repo.updateItem(uuid, draft);
        for (final img in _newImages) {
          await widget.repo.addImage(uuid, img, makeMain: widget.item!.mainImageUuid == null);
        }
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on OwnerDeniedException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: widget.item == null ? OS.newProduct : OS.editProduct,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              controller: _name,
              decoration: InputDecoration(labelText: OS.productName, isDense: true),
              validator: (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null,
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(
                  flex: 3,
                  child: InputDecorator(
                    decoration: InputDecoration(labelText: ot('التصنيف', 'Catégorie'), isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _rootUuid,
                        isExpanded: true,
                        isDense: true,
                        hint: Text(ot('اختر', 'Choisir'),
                            style: TextStyle(fontSize: 12, color: appMuted(c))),
                        items: <DropdownMenuItem<String>>[
                          for (final node in _tree)
                            DropdownMenuItem<String>(
                              value: node.uuid,
                              child: Text(node.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                            ),
                        ],
                        onChanged: (v) => setState(() {
                          _rootUuid = v;
                          _subUuid = null;
                        }),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: InputDecorator(
                    decoration: InputDecoration(labelText: ot('فرعي', 'Sous-cat.'), isDense: true),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _subUuid,
                        isExpanded: true,
                        isDense: true,
                        hint: Text('—', style: TextStyle(fontSize: 12, color: appMuted(c))),
                        items: <DropdownMenuItem<String>>[
                          for (final node in _tree)
                            if (node.uuid == _rootUuid)
                              for (final sub in node.children)
                                DropdownMenuItem<String>(
                                  value: sub.uuid,
                                  child: Text(sub.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                                ),
                        ],
                        onChanged: _rootUuid == null
                            ? null
                            : (v) => setState(() => _subUuid = v),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _supplier,
              decoration: InputDecoration(
                  labelText: ot('المورّد', 'Fournisseur'), isDense: true),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _purchase,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration:
                        InputDecoration(labelText: OS.purchasePrice, suffixText: 'DH', isDense: true),
                    validator: (v) => (parseAmount(v ?? '') ?? -1) < 0 ? OS.requiredField : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _sale,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration:
                        InputDecoration(
                            labelText: '${OS.salePrice} (مرجعي)',
                            suffixText: 'DH',
                            isDense: true),
                    validator: (v) => (parseAmount(v ?? '') ?? -1) < 0 ? OS.requiredField : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _qty,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: OS.qty, isDense: true),
                    validator: (v) => (parseAmount(v ?? '') ?? -1) < 0 ? OS.requiredField : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _low,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: OS.lowStockAlert, isDense: true),
                  ),
                ),
              ],
            ),
            if (widget.item == null) ...<Widget>[
              const SizedBox(height: 10),
              TextFormField(
                controller: _purchaseDate,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                    labelText: ot('تاريخ الشراء', "Date d'achat"), isDense: true),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) _purchaseDate.text = isoDate(picked);
                },
              ),
            ],
            const SizedBox(height: 10),
            TextFormField(
              controller: _desc,
              maxLines: 2,
              decoration: InputDecoration(labelText: OS.description, isDense: true),
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _notes,
              maxLines: 2,
              decoration: InputDecoration(labelText: OS.notes, isDense: true),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: ownerLabel(c, '${OS.images} (${_newImages.length})')),
                TextButton.icon(
                  onPressed: _pickImages,
                  icon: const Icon(Icons.add_photo_alternate_rounded, size: 18),
                  label: Text(OS.addImages, style: const TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
            if (_newImages.isNotEmpty)
              SizedBox(
                height: 64,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _newImages.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (_, i) => Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.memory(
                          Uint8List.fromList(_newImages[i].bytes),
                          width: 64,
                          height: 64,
                          fit: BoxFit.cover,
                        ),
                      ),
                      Positioned(
                        top: 2,
                        right: 2,
                        child: GestureDetector(
                          onTap: () => setState(() => _newImages.removeAt(i)),
                          child: Container(
                            decoration: const BoxDecoration(
                              color: Color(0xCC000000),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.close_rounded, size: 14, color: Colors.white),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: appBad(c), fontSize: 12)),
            ],
            const SizedBox(height: 16),
            PrimaryButton(
              label: _saving ? '…' : ot('حفظ', 'Enregistrer'),
              icon: Icons.save_rounded,
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════ إدارة تصنيفات السلع ══════════════════════

/// إدارة شجرة التصنيفات: إضافة رئيسية/فرعية، تعديل الاسم، حذف آمن
/// (الحذف لا يمسّ أي منتوج: تُفرَّغ السلع من التصنيف فقط).
class GoodsCategoriesSheet extends StatefulWidget {
  final GoodsRepository repo;
  const GoodsCategoriesSheet({super.key, required this.repo});

  @override
  State<GoodsCategoriesSheet> createState() => _GoodsCategoriesSheetState();
}

class _GoodsCategoriesSheetState extends State<GoodsCategoriesSheet> {
  List<GoodsCategoryNode> _tree = const <GoodsCategoryNode>[];
  bool _loading = true;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await widget.repo.ensureDefaultCategories();
      final tree = await widget.repo.categoryTree();
      if (!mounted) return;
      setState(() {
        _tree = tree;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<String?> _promptName({required String title, String initial = ''}) async {
    final ctrl = TextEditingController(text: initial);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: ot('اسم التصنيف', 'Nom de la catégorie')),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ot('إلغاء', 'Annuler')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(ot('حفظ', 'Enregistrer')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return (name == null || name.isEmpty) ? null : name;
  }

  Future<void> _add({String parentUuid = ''}) async {
    final name = await _promptName(
      title: parentUuid.isEmpty
          ? ot('تصنيف رئيسي جديد', 'Nouvelle catégorie')
          : ot('تصنيف فرعي جديد', 'Nouvelle sous-catégorie'),
    );
    if (name == null) return;
    try {
      await widget.repo.createCategory(name, parentUuid: parentUuid);
      _changed = true;
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _rename(GoodsCategory g) async {
    final name = await _promptName(
      title: ot('تعديل اسم التصنيف', 'Renommer la catégorie'),
      initial: g.name,
    );
    if (name == null || name == g.name) return;
    try {
      await widget.repo.renameCategory(g.uuid, name);
      _changed = true;
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _delete(GoodsCategory g) async {
    final ok = await ownerConfirm(
      context,
      '${ot('حذف التصنيف', 'Supprimer la catégorie')}: ${g.name}\n'
      '${ot('لن تُحذف أي سلعة — تُفرَّغ فقط من التصنيف.', 'Aucun produit ne sera supprimé.')}',
    );
    if (!ok) return;
    try {
      await widget.repo.deleteCategory(g.uuid);
      _changed = true;
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: ot('تصنيفات السلع', 'Catégories des produits'),
      trailing: IconButton(
        tooltip: ot('تصنيف رئيسي', 'Catégorie'),
        onPressed: () => _add(),
        icon: Icon(Icons.create_new_folder_rounded, color: appEmerald(c), size: 20),
      ),
      onClose: () => Navigator.of(context).pop(_changed),
      child: _loading
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: CircularProgressIndicator()),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, style: TextStyle(color: appBad(c), fontSize: 12)),
                  ),
                if (_tree.isEmpty)
                  Text(ot('لا توجد تصنيفات بعد.', 'Aucune catégorie.'),
                      style: TextStyle(fontSize: 12, color: appMuted(c)))
                else
                  for (final node in _tree) ...<Widget>[
                    _row(c, node.category, indent: 0, canDelete: true),
                    for (final sub in node.children)
                      _row(c, sub, indent: 18, canDelete: true),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 8, bottom: 8),
                      child: TextButton.icon(
                        onPressed: () => _add(parentUuid: node.uuid),
                        icon: const Icon(Icons.add_rounded, size: 16),
                        label: Text(
                          ot('تصنيف فرعي', 'Sous-catégorie'),
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                    Divider(height: 1, color: appBorder(c)),
                    const SizedBox(height: 4),
                  ],
                const SizedBox(height: 10),
                PrimaryButton(
                  label: ot('تصنيف رئيسي جديد', 'Nouvelle catégorie'),
                  icon: Icons.library_add_rounded,
                  onPressed: () => _add(),
                ),
              ],
            ),
    );
  }

  Widget _row(BuildContext c, GoodsCategory g, {required double indent, required bool canDelete}) {
    return Padding(
      padding: EdgeInsetsDirectional.only(start: indent, top: 2, bottom: 2),
      child: Row(
        children: <Widget>[
          Icon(
            g.isRoot ? Icons.folder_rounded : Icons.subdirectory_arrow_left_rounded,
            size: 15,
            color: g.isRoot ? appGold(c) : appMuted(c),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              g.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: g.isRoot ? FontWeight.w900 : FontWeight.w700,
                color: appText(c),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: OS.edit,
            onPressed: () => _rename(g),
            icon: Icon(Icons.edit_outlined, size: 16, color: appGood(c)),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: OS.delete,
            onPressed: canDelete ? () => _delete(g) : null,
            icon: Icon(Icons.delete_outline_rounded, size: 16, color: appBad(c)),
          ),
        ],
      ),
    );
  }
}
