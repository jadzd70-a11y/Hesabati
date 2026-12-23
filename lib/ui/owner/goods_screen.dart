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
  List<String> _categories = const <String>[];
  GoodsStats _stats = GoodsStats.empty;
  bool _loading = true;
  String? _filterCategory;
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
      final items = await _repo.list(
        query: _search.text,
        category: _filterCategory,
        onlyLow: _filter == _StockFilter.low,
        onlyOut: _filter == _StockFilter.out,
      );
      final stats = await _repo.stats();
      final cats = await _repo.categories();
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
        _categories = cats;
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
    }
  }

  Future<void> _openForm() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GoodsFormSheet(repo: _repo),
    );
    if (saved == true) {
      await _load();
      widget.onDataChanged?.call();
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
        children: [
          UnifiedPageHeader(
            title: OS.goodsTitle,
            subtitle: OS.ownerOnly,
            icon: Icons.inventory_2_rounded,
            onLeading: widget.onDashboard,
            onSettings: widget.onOpenSettings,
          ),
          Expanded(
            child: !_allowed
                ? EmptyState(icon: Icons.lock_outline_rounded, message: OS.ownerOnly)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 110),
                      children: [
                        _statsGrid(c),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _search,
                          style: TextStyle(
                              fontSize: 13, color: appText(c), fontWeight: FontWeight.w600),
                          decoration: InputDecoration(
                            hintText: OS.searchGoods,
                            prefixIcon: const Icon(Icons.search_rounded, size: 20),
                            isDense: true,
                          ),
                          onChanged: (_) => _load(),
                        ),
                        const SizedBox(height: 10),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              OwnerChip(
                                label: OS.all,
                                active: _filter == _StockFilter.all && _filterCategory == null,
                                onTap: () {
                                  setState(() {
                                    _filter = _StockFilter.all;
                                    _filterCategory = null;
                                  });
                                  _load();
                                },
                              ),
                              for (final f in <_StockFilter>[_StockFilter.low, _StockFilter.out])
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(start: 6),
                                  child: OwnerChip(
                                    label: f == _StockFilter.low ? OS.lowStock : OS.outOfStock,
                                    active: _filter == f,
                                    onTap: () {
                                      setState(() => _filter = f);
                                      _load();
                                    },
                                  ),
                                ),
                              for (final cat in _categories)
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(start: 6),
                                  child: OwnerChip(
                                    label: cat,
                                    active: _filterCategory == cat,
                                    onTap: () {
                                      setState(() {
                                        _filterCategory = _filterCategory == cat ? null : cat;
                                      });
                                      _load();
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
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
                        else
                          ..._items.map((g) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _itemCard(c, g),
                              )),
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
              label: Text(OS.newProduct,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
            )
          : null,
    );
  }

  Widget _statsGrid(BuildContext c) {
    final width = (MediaQuery.of(c).size.width - 14 * 2 - 10) / 2;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.products,
            value: '${_stats.products}',
            icon: Icons.category_rounded,
            color: appEmerald(c),
          ),
        ),
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.totalQty,
            value: fmtNumber(_stats.totalQty),
            icon: Icons.numbers_rounded,
            color: appGold(c),
          ),
        ),
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.stockValue,
            value: fmtMoney(_stats.stockValue),
            icon: Icons.account_balance_wallet_rounded,
            color: appGood(c),
          ),
        ),
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.outOfStock,
            value: '${_stats.outOfStock} · ${OS.lowStock}: ${_stats.lowStock}',
            icon: Icons.warning_amber_rounded,
            color: appBad(c),
          ),
        ),
      ],
    );
  }

  Widget _itemCard(BuildContext c, GoodsItem g) {
    final statusColor = g.isOut ? appBad(c) : (g.isLow ? appGold(c) : appGood(c));
    final thumbnail = _mainImages[g.uuid];
    return PremiumCard(
      padding: const EdgeInsets.all(10),
      child: InkWell(
        onTap: () => _openDetails(g),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: 58,
                height: 58,
                color: appSurfaceHigh(c),
                child: thumbnail == null
                    ? Icon(Icons.image_outlined, size: 22, color: appMuted(c))
                    : Image.memory(
                        Uint8List.fromList(_decode(thumbnail)),
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        errorBuilder: (_, __, ___) =>
                            Icon(Icons.broken_image_outlined, size: 20, color: appMuted(c)),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          g.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w900, color: appText(c)),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                        ),
                        child: Text(
                          g.isOut ? OS.outOfStock : (g.isLow ? OS.lowStock : OS.available),
                          style: TextStyle(
                              fontSize: 8.5, fontWeight: FontWeight.w900, color: statusColor),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${g.category.isEmpty ? '—' : g.category} · ${OS.qty}: ${fmtNumber(g.qty)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Text('${OS.purchasePrice}: ${fmtMoney(g.purchasePrice)}',
                          style: TextStyle(fontSize: 10, color: appMuted(c))),
                      const SizedBox(width: 8),
                      Text('${OS.salePrice}: ${fmtMoney(g.salePrice)}',
                          style: TextStyle(
                              fontSize: 10, fontWeight: FontWeight.w700, color: appGold(c))),
                    ],
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_left_rounded, size: 18, color: appMuted(c)),
          ],
        ),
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
  const GoodsFormSheet({super.key, required this.repo, this.item});

  @override
  State<GoodsFormSheet> createState() => _GoodsFormSheetState();
}

class _GoodsFormSheetState extends State<GoodsFormSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _category;
  late final TextEditingController _purchase;
  late final TextEditingController _sale;
  late final TextEditingController _qty;
  late final TextEditingController _low;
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
    _category = TextEditingController(text: it?.category ?? '');
    _purchase = TextEditingController(text: it == null ? '' : it.purchasePrice.toStringAsFixed(2));
    _sale = TextEditingController(text: it == null ? '' : it.salePrice.toStringAsFixed(2));
    _qty = TextEditingController(text: it == null ? '' : fmtNumber(it.qty));
    _low = TextEditingController(text: it == null ? '1' : fmtNumber(it.lowStock));
    _desc = TextEditingController(text: it?.description ?? '');
    _notes = TextEditingController(text: it?.notes ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _category.dispose();
    _purchase.dispose();
    _sale.dispose();
    _qty.dispose();
    _low.dispose();
    _desc.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickImages() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.image, allowMultiple: true);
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
        category: _category.text.trim(),
        purchasePrice: parseAmount(_purchase.text) ?? 0,
        salePrice: parseAmount(_sale.text) ?? 0,
        qty: parseAmount(_qty.text) ?? 0,
        lowStock: parseAmount(_low.text) ?? 0,
        description: _desc.text,
        notes: _notes.text,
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
            TextFormField(
              controller: _category,
              decoration: InputDecoration(labelText: OS.category, isDense: true),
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
                        InputDecoration(labelText: OS.salePrice, suffixText: 'DH', isDense: true),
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
