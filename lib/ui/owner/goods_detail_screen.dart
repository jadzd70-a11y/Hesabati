import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/goods_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'goods_forms.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';

String cageTypeLabel(String type) => switch (type) {
      'chrome' => 'كرومي',
      'brand' => 'ماركات',
      'normal' => 'عادي',
      _ => type,
    };

/// تفاصيل منتوج — معرض صور كامل، تغيير الصورة الرئيسية، تحديث الكمية،
/// سجل حركات المخزون، وتعديل/حذف المنتوج.
class GoodsDetailScreen extends StatefulWidget {
  final GoodsRepository repo;
  final GoodsItem item;
  const GoodsDetailScreen({super.key, required this.repo, required this.item});

  @override
  State<GoodsDetailScreen> createState() => _GoodsDetailScreenState();
}

class _GoodsDetailScreenState extends State<GoodsDetailScreen> {
  late GoodsItem _item = widget.item;
  List<GoodsImage> _images = const <GoodsImage>[];
  List<GoodsStockMove> _moves = const <GoodsStockMove>[];
  List<GoodsPurchase> _purchases = const <GoodsPurchase>[];
  bool _busy = false;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final images = await widget.repo.images(_item.uuid);
    final moves = await widget.repo.moves(_item.uuid);
    final allPurchases = await widget.repo.purchases();
    final fresh = await widget.repo.get(_item.uuid);
    if (!mounted) return;
    setState(() {
      _images = images;
      _moves = moves;
      _purchases = allPurchases
          .where((p) => p.goodsUuid == _item.uuid)
          .toList(growable: false);
      if (fresh != null) _item = fresh;
    });
  }

  Future<void> _addImages() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.image);
      if (result.isEmpty) return;
      setState(() => _busy = true);
      for (final f in result) {
        final path = f.path;
        if (path == null) continue;
        final bytes = await File(path).readAsBytes();
        if (bytes.length > GoodsRepository.maxImageBytes) continue;
        await widget.repo.addImage(
          _item.uuid,
          GoodsImageInput(bytes: bytes),
          makeMain: _item.mainImageUuid == null,
        );
      }
      _changed = true;
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteImage(GoodsImage img) async {
    final ok = await ownerConfirm(
      context,
      ot('حذف هذه الصورة؟', 'Supprimer cette photo ?'),
    );
    if (!ok) return;
    await widget.repo.deleteImage(img.uuid);
    _changed = true;
    await _load();
  }

  Future<void> _setMain(GoodsImage img) async {
    await widget.repo.setMainImage(_item.uuid, img.uuid);
    _changed = true;
    await _load();
  }

  Future<void> _updateQty() async {
    final controller = TextEditingController(text: fmtNumber(_item.qty));
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(OS.updateQty,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: OS.newQty, suffixText: 'قطعة'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ot('إلغاء', 'Annuler'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, parseAmount(controller.text)),
            child: Text(ot('تحديث', 'Mettre à jour')),
          ),
        ],
      ),
    );
    if (value == null || value < 0) return;
    await widget.repo.updateQty(_item.uuid, value);
    _changed = true;
    await _load();
  }

  /// تجديد المخزون عند شراء كمية جديدة: كمية + ثمن الشراء + تاريخ + ملاحظة.
  ///
  /// لا يوجد تسجيل بيع في صفحة السلع، ولا خصم تلقائي بسبب بيع.
  Future<void> _addStock() async {
    final supplierCtrl = TextEditingController(text: _item.supplier);
    final qtyCtrl = TextEditingController(text: '1');
    final costCtrl = TextEditingController(text: fmtNumber(_item.purchasePrice));
    final dateCtrl = TextEditingController(text: isoDate(DateTime.now()));
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ot('تجديد المخزون', 'Réapprovisionner'),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: qtyCtrl,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: ot('الكمية المشتراة', 'Quantité achetée')),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: costCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                    labelText: ot('ثمن الشراء للوحدة', "Prix d'achat unitaire"),
                    suffixText: 'DH'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: dateCtrl,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: ot('تاريخ الشراء', "Date d'achat")),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: ctx,
                    initialDate: DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) dateCtrl.text = isoDate(picked);
                },
              ),
              const SizedBox(height: 8),
              TextField(
                controller: supplierCtrl,
                decoration: InputDecoration(labelText: ot('المورّد', 'Fournisseur')),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: noteCtrl,
                decoration: InputDecoration(labelText: ot('ملاحظة', 'Remarque')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ot('إلغاء', 'Annuler'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ot('إضافة للمخزون', 'Ajouter'))),
        ],
      ),
    );
    if (ok != true) return;
    final qty = parseAmount(qtyCtrl.text) ?? 0;
    final cost = parseAmount(costCtrl.text);
    final date = dateCtrl.text.trim();
    if (qty <= 0 || date.isEmpty) return;
    try {
      await widget.repo.addStock(
        goodsUuid: _item.uuid,
        qty: qty,
        date: date,
        unitCost: cost,
        note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
        supplier: supplierCtrl.text.trim(),
      );
      _changed = true;
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _edit() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GoodsFormSheet(repo: widget.repo, item: _item),
    );
    if (saved == true) {
      _changed = true;
      await _load();
    }
  }

  Future<void> _delete() async {
    final ok = await ownerConfirm(context, '${OS.deleteProduct}؟\n${OS.deleteConfirm}');
    if (!ok) return;
    await widget.repo.deleteItem(_item.uuid);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final statusColor = _item.isUnknownQty
        ? appMuted(c)
        : (_item.isOut ? appBad(c) : (_item.isLow ? appGold(c) : appGood(c)));
    final statusText = _item.isUnknownQty
        ? 'غير محددة'
        : (_item.isOut ? OS.outOfStock : (_item.isLow ? OS.lowStock : OS.available));
    return Scaffold(
        backgroundColor: appBg(c),
        body: Column(
          children: [
            UnifiedPageHeader(
              title: _item.name,
              subtitle: _item.category.isEmpty ? OS.goodsTitle : _item.category,
              icon: Icons.inventory_2_rounded,
              onLeading: () => Navigator.of(context).pop(_changed),
              leadingIcon: Icons.arrow_forward_rounded,
              leadingTooltip: ot('رجوع', 'Retour'),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 30),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextButton.icon(
                          onPressed: _edit,
                          icon: const Icon(Icons.edit_rounded, size: 17),
                          label: Text(OS.editProduct,
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextButton.icon(
                          onPressed: _delete,
                          icon: Icon(Icons.delete_outline_rounded, size: 17, color: appBad(c)),
                          label: Text(OS.deleteProduct,
                              style: TextStyle(
                                  fontSize: 11.5, fontWeight: FontWeight.w800, color: appBad(c))),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // معرض الصور
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SectionHeader(
                          icon: Icons.photo_library_rounded,
                          title: OS.images,
                          trailing: TextButton.icon(
                            onPressed: _busy ? null : _addImages,
                            icon: const Icon(Icons.add_photo_alternate_rounded, size: 18),
                            label: Text(OS.addImages, style: const TextStyle(fontSize: 11)),
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (_images.isEmpty)
                          Text(OS.noImages,
                              style: TextStyle(fontSize: 12, color: appMuted(c)))
                        else
                          SizedBox(
                            height: 120,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _images.length,
                              separatorBuilder: (_, __) => const SizedBox(width: 8),
                              itemBuilder: (_, i) {
                                final img = _images[i];
                                return GestureDetector(
                                  onTap: () => _setMain(img),
                                  child: Stack(
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(14),
                                        child: Image.memory(
                                          Uint8List.fromList(img.bytes),
                                          width: 120,
                                          height: 120,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => Container(
                                            width: 120,
                                            height: 120,
                                            color: appSurfaceHigh(c),
                                            child: Icon(Icons.broken_image_outlined,
                                                color: appMuted(c)),
                                          ),
                                        ),
                                      ),
                                      Positioned(
                                        top: 4,
                                        left: 4,
                                        child: GestureDetector(
                                          onTap: () => _deleteImage(img),
                                          child: Container(
                                            padding: const EdgeInsets.all(3),
                                            decoration: const BoxDecoration(
                                              color: Color(0xCC000000),
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(Icons.close_rounded,
                                                size: 13, color: Colors.white),
                                          ),
                                        ),
                                      ),
                                      if (img.isMain)
                                        Positioned(
                                          bottom: 4,
                                          right: 4,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: kGold,
                                              borderRadius: BorderRadius.circular(999),
                                            ),
                                            child: Text(OS.mainImage,
                                                style: TextStyle(
                                                    fontSize: 8.5,
                                                    fontWeight: FontWeight.w900,
                                                    color: kEmeraldDark)),
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        if (_images.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            ot('اضغط على صورة لتعيينها رئيسية', 'Touchez une photo pour la définir principale'),
                            style: TextStyle(fontSize: 10, color: appMuted(c)),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // الحالة والأرقام
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.inventory_2_rounded, size: 18, color: appEmerald(c)),
                            const SizedBox(width: 8),
                            Text(
                                _item.isUnknownQty
                                    ? '${OS.qty}: غير محددة'
                                    : '${OS.qty}: ${fmtNumber(_item.qty)}',
                                style: TextStyle(
                                    fontSize: 14, fontWeight: FontWeight.w900, color: appText(c))),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                              ),
                              child: Text(
                                statusText,
                                style: TextStyle(
                                    fontSize: 9, fontWeight: FontWeight.w900, color: statusColor),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(child: _kv(c, OS.purchasePrice, fmtMoney(_item.purchasePrice))),
                            Expanded(child: _kv(c, OS.salePrice, fmtMoney(_item.salePrice))),
                            Expanded(child: _kv(c, OS.stockValue, fmtMoney(_item.stockValue))),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _kv(
                                c,
                                'القسم',
                                GoodsSection.label(_item.section),
                              ),
                            ),
                            Expanded(
                              child: _kv(
                                c,
                                'الماركة / النوع',
                                _item.brand.isNotEmpty
                                    ? _item.brand
                                    : (_item.plateQuality.isNotEmpty
                                        ? _item.plateQuality
                                        : (_item.cageType.isEmpty
                                            ? '—'
                                            : cageTypeLabel(_item.cageType))),
                              ),
                            ),
                            Expanded(
                              child: _kv(
                                c,
                                'ثمن التركيب',
                                _item.installPrice > 0
                                    ? fmtMoney(_item.installPrice)
                                    : '—',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _kv(
                                c,
                                OS.category,
                                _item.category.trim().isEmpty ? '—' : _item.category,
                              ),
                            ),
                            Expanded(
                              child: _kv(
                                c,
                                ot('المورّد', 'Fournisseur'),
                                _item.supplier.trim().isEmpty ? '—' : _item.supplier,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _kv(
                                c,
                                ot('الاستعمال في الترقيم', 'Usage plaques'),
                                _item.plateRole.isEmpty
                                    ? '—'
                                    : GoodsPlateRole.label(_item.plateRole),
                              ),
                            ),
                            Expanded(child: _kv(c, OS.qty, fmtNumber(_item.qty))),
                            Expanded(
                              child: _kv(
                                c,
                                ot('حدّ التنبيه', 'Seuil'),
                                fmtNumber(_item.lowStock),
                              ),
                            ),
                          ],
                        ),
                        if ((_item.description ?? '').trim().isNotEmpty) ...[
                          const SizedBox(height: 12),
                          _kv(c, OS.description, _item.description!),
                        ],
                        if ((_item.notes ?? '').trim().isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _kv(c, OS.notes, _item.notes!),
                        ],
                        const SizedBox(height: 12),
                        OwnerSoftButton(
                          label: ot('تجديد المخزون', 'Réapprovisionner'),
                          icon: Icons.add_box_rounded,
                          color: appGood(c),
                          onTap: _addStock,
                        ),
                        const SizedBox(height: 8),
                        SecondaryButton(
                          label: OS.updateQty,
                          icon: Icons.tune_rounded,
                          onPressed: _updateQty,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SectionHeader(
                            icon: Icons.shopping_bag_rounded, title: 'المشتريات السابقة'),
                        const SizedBox(height: 6),
                        if (_purchases.isEmpty)
                          Text('لا توجد مشتريات مسجّلة',
                              style: TextStyle(fontSize: 11.5, color: appMuted(c)))
                        else
                          ..._purchases.take(10).map((p) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.receipt_long_rounded,
                                        size: 14, color: appGold(c)),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${p.date} · الكمية ${fmtNumber(p.qty)} · '
                                        'ثمن الشراء ${fmtMoney(p.unitCost)}'
                                        '${p.supplier.isEmpty ? '' : ' · ${p.supplier}'}',
                                        style: TextStyle(
                                            fontSize: 10.5, color: appText(c)),
                                      ),
                                    ),
                                  ],
                                ),
                              )),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SectionHeader(icon: Icons.swap_vert_rounded, title: OS.stockMoves),
                        const SizedBox(height: 6),
                        if (_moves.isEmpty)
                          Text(ot('لا توجد حركات', 'Aucun mouvement'),
                              style: TextStyle(fontSize: 11.5, color: appMuted(c)))
                        else
                          ..._moves.take(20).map((m) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 5),
                                child: Row(
                                  children: [
                                    Icon(
                                      m.delta >= 0
                                          ? Icons.arrow_upward_rounded
                                          : Icons.arrow_downward_rounded,
                                      size: 15,
                                      color: m.delta >= 0 ? appGood(c) : appBad(c),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${m.delta >= 0 ? '+' : ''}${fmtNumber(m.delta)}',
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800,
                                          color: m.delta >= 0 ? appGood(c) : appBad(c)),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '${goodsMoveLabel(m)} · ${OS.qty}: ${fmtNumber(m.qtyAfter)}',
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                                          ),
                                          if ((m.reason ?? '').contains('ترقيم'))
                                            Container(
                                              margin: const EdgeInsets.only(top: 2),
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 6, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: appGold(c).withValues(alpha: 0.16),
                                                borderRadius: BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                ot('مرتبطة بعملية ترقيم', 'Liée à une plaque'),
                                                style: TextStyle(
                                                  fontSize: 8.5,
                                                  fontWeight: FontWeight.w900,
                                                  color: appGold(c),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      m.createdAt.length >= 10 ? m.createdAt.substring(0, 10) : '',
                                      style: TextStyle(fontSize: 9.5, color: appMuted(c)),
                                    ),
                                  ],
                                ),
                              )),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
    );
  }

  Widget _kv(BuildContext c, String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(fontSize: 9.5, color: appMuted(c), fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: appText(c))),
        ],
      );
}
