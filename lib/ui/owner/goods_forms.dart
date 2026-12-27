import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../data/goods_repository.dart';
import '../../data/owner_access.dart';
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';
import 'plate_editor.dart';

/// قائمة مسطّحة لصنف وكل فروعه (للاختيار والإظهار).
List<GoodsCategoryNode> flattenCategories(List<GoodsCategoryNode> tree) => <GoodsCategoryNode>[
      for (final node in tree) ...node.flatten(),
    ];

/// عمق الصنف داخل الشجرة (0 للجذور).
int categoryDepth(List<GoodsCategoryNode> flat, String uuid) {
  var depth = 0;
  String? current;
  for (final n in flat) {
    if (n.uuid == uuid) current = n.category.parentUuid;
  }
  var guard = 0;
  while (current != null && current.isNotEmpty && guard < 12) {
    depth++;
    final parent = current;
    current = null;
    for (final n in flat) {
      if (n.uuid == parent) current = n.category.parentUuid;
    }
    guard++;
  }
  return depth;
}

/// شعار/صورة صنف جاهزة للعرض (أو أيقونة بديلة).
class CategoryImage extends StatelessWidget {
  final String imageB64;
  final double size;
  final IconData fallback;
  const CategoryImage({
    super.key,
    required this.imageB64,
    this.size = 40,
    this.fallback = Icons.category_rounded,
  });

  @override
  Widget build(BuildContext context) {
    Uint8List? bytes;
    try {
      bytes = imageB64.isEmpty ? null : base64Decode(imageB64);
    } catch (_) {
      bytes = null;
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: appSurfaceHigh(context),
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(color: appBorder(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: bytes == null
          ? Icon(fallback, size: size * 0.5, color: appGold(context))
          : Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true),
    );
  }
}

// ══════════════════════ نموذج السلعة ══════════════════════

class GoodsFormSheet extends StatefulWidget {
  final GoodsRepository repo;
  final GoodsItem? item;
  final List<GoodsCategoryNode> tree;

  /// القسم المفتوح حالياً في صفحة السلع (السلع/الترقيم/الكاج).
  final String initialSection;

  const GoodsFormSheet({
    super.key,
    required this.repo,
    this.item,
    this.tree = const <GoodsCategoryNode>[],
    this.initialSection = GoodsSection.goods,
  });

  @override
  State<GoodsFormSheet> createState() => _GoodsFormSheetState();
}

class _GoodsFormSheetState extends State<GoodsFormSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _supplier;
  late final TextEditingController _purchase;
  late final TextEditingController _sale;
  late final TextEditingController _qty;
  late final TextEditingController _low;
  late final TextEditingController _unit;
  late final TextEditingController _purchaseDate;
  late final TextEditingController _desc;
  late final TextEditingController _notes;
  final List<GoodsImageInput> _newImages = <GoodsImageInput>[];
  late List<GoodsCategoryNode> _tree;
  String _categoryUuid = '';
  String _plateRole = '';
  String _section = GoodsSection.goods;
  String _plateQuality = '';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final it = widget.item;
    _name = TextEditingController(text: it?.name ?? '');
    _supplier = TextEditingController(text: it?.supplier ?? '');
    _purchase = TextEditingController(text: it == null ? '' : it.purchasePrice.toStringAsFixed(2));
    _sale = TextEditingController(text: it == null ? '' : it.salePrice.toStringAsFixed(2));
    _qty = TextEditingController(text: it == null ? '' : fmtNumber(it.qty));
    _low = TextEditingController(text: it == null ? '1' : fmtNumber(it.lowStock));
    _unit = TextEditingController(text: (it?.unit.trim().isNotEmpty ?? false) ? it!.unit : 'قطعة');
    _purchaseDate = TextEditingController(text: isoDate(DateTime.now()));
    _desc = TextEditingController(text: it?.description ?? '');
    _notes = TextEditingController(text: it?.notes ?? '');
    _tree = widget.tree;
    _categoryUuid = it?.categoryUuid ?? '';
    _plateRole = it?.plateRole ?? '';
    _section = it?.section ?? widget.initialSection;
    _plateQuality = it?.plateQuality ?? '';
    if (it == null && _section != GoodsSection.goods && _plateRole.isEmpty) {
      _plateRole = _section == GoodsSection.cages
          ? GoodsPlateRole.cageCar
          : GoodsPlateRole.plate;
    }
    if (_tree.isEmpty) _loadTree();
  }

  @override
  void dispose() {
    _name.dispose();
    _supplier.dispose();
    _purchase.dispose();
    _sale.dispose();
    _qty.dispose();
    _low.dispose();
    _unit.dispose();
    _purchaseDate.dispose();
    _desc.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _loadTree() async {
    try {
      await widget.repo.ensureDefaultCategories();
      final tree = await widget.repo.categoryTree();
      if (!mounted) return;
      setState(() => _tree = tree);
    } catch (_) {
      // الأصناف اختيارية — لا تُعطّل حفظ السلعة.
    }
  }

  String get _categoryName {
    for (final node in flattenCategories(_tree)) {
      if (node.uuid == _categoryUuid) return node.name;
    }
    return widget.item?.category ?? '';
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
        categoryUuid: _categoryUuid,
        supplier: _supplier.text.trim(),
        plateRole: _plateRole,
        purchasePrice: parseAmount(_purchase.text) ?? 0,
        salePrice: parseAmount(_sale.text) ?? 0,
        qty: parseAmount(_qty.text) ?? 0,
        lowStock: parseAmount(_low.text) ?? 0,
        unit: _unit.text.trim().isEmpty ? 'قطعة' : _unit.text.trim(),
        section: _section,
        plateQuality: _plateQuality,
        description: _desc.text,
        notes: _notes.text,
        purchaseDate: widget.item == null ? _purchaseDate.text.trim() : '',
      );
      if (widget.item == null) {
        await widget.repo.createItem(draft, images: _newImages);
      } else {
        await widget.repo.updateItem(widget.item!.uuid, draft);
        for (final img in _newImages) {
          await widget.repo.addImage(widget.item!.uuid, img,
              makeMain: widget.item!.mainImageUuid == null);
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
    final flat = flattenCategories(_tree);
    return OwnerSheet(
      title: widget.item == null ? OS.newProduct : OS.editProduct,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextFormField(
              controller: _name,
              decoration: InputDecoration(labelText: OS.productName, isDense: true),
              validator: (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null,
            ),
            const SizedBox(height: 10),
            InputDecorator(
              decoration: InputDecoration(
                labelText: ot('الصنف / الفرع', 'Catégorie'),
                isDense: true,
                suffixIcon: IconButton(
                  tooltip: ot('إدارة الأصناف', 'Gérer'),
                  onPressed: () async {
                    await showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => GoodsCategoriesSheet(repo: widget.repo),
                    );
                    await _loadTree();
                  },
                  icon: const Icon(Icons.account_tree_rounded, size: 18),
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _categoryUuid.isEmpty ? '' : _categoryUuid,
                  isExpanded: true,
                  isDense: true,
                  items: <DropdownMenuItem<String>>[
                    DropdownMenuItem<String>(
                      value: '',
                      child: Text(ot('بلا صنف', 'Sans catégorie'),
                          style: TextStyle(fontSize: 12, color: appMuted(c))),
                    ),
                    for (final node in flat)
                      DropdownMenuItem<String>(
                        value: node.uuid,
                        child: Text(
                          '${'— ' * categoryDepth(flat, node.uuid)}${node.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() => _categoryUuid = v ?? ''),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              ot('القسم', 'Section'),
              style: TextStyle(
                  fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(context)),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              children: <Widget>[
                for (final sec in GoodsSection.all)
                  ChoiceChip(
                    key: Key('form_section_$sec'),
                    label: Text(GoodsSection.label(sec),
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
                    selected: _section == sec,
                    onSelected: (_) => setState(() {
                      _section = sec;
                      if (sec == GoodsSection.cages &&
                          !_plateRole.startsWith('cage_') &&
                          _plateRole != GoodsPlateRole.logo) {
                        _plateRole = GoodsPlateRole.cageCar;
                      } else if (sec == GoodsSection.plates &&
                          (_plateRole.isEmpty ||
                              _plateRole.startsWith('cage_') ||
                              _plateRole == GoodsPlateRole.logo)) {
                        _plateRole = GoodsPlateRole.plate;
                      } else if (sec == GoodsSection.goods) {
                        _plateRole = GoodsPlateRole.none;
                        _plateQuality = '';
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _supplier,
              decoration:
                  InputDecoration(labelText: ot('المورّد', 'Fournisseur'), isDense: true),
            ),
            const SizedBox(height: 10),
            InputDecorator(
              decoration: InputDecoration(
                labelText: ot('نوع الاستعمال في الترقيم', 'Usage plaques'),
                isDense: true,
                helperText: ot(
                  'يُستهلك تلقائياً عند تسجيل عملية ترقيم حسب المركبة والكاج.',
                  'Consommé automatiquement selon véhicule et cage.',
                ),
                helperMaxLines: 2,
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: GoodsPlateRole.all.contains(_plateRole) ? _plateRole : GoodsPlateRole.none,
                  isExpanded: true,
                  isDense: true,
                  items: <DropdownMenuItem<String>>[
                    DropdownMenuItem<String>(
                      value: GoodsPlateRole.none,
                      child: Text(
                        'غير مخصّصة للترقيم',
                        style: TextStyle(fontSize: 12, color: appMuted(c)),
                      ),
                    ),
                    for (final role in GoodsPlateRole.all)
                      DropdownMenuItem<String>(
                        value: role,
                        child: Text(
                          GoodsPlateRole.label(role),
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() {
                    _plateRole = v ?? GoodsPlateRole.none;
                    if (_plateRole != GoodsPlateRole.plate) _plateQuality = '';
                  }),
                ),
              ),
            ),
            if (_plateRole == GoodsPlateRole.plate) ...<Widget>[
              const SizedBox(height: 10),
              InputDecorator(
                decoration: InputDecoration(
                  labelText: ot('نوع اللوحة المرتبط', 'Type de plaque'),
                  isDense: true,
                  helperText: ot(
                    'بهذا الربط تُخصم لوحة الفرنسية فقط عند اختيارها في الترقيم.',
                    'Lie la qualité à ce produit précis.',
                  ),
                  helperMaxLines: 2,
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('goods_plate_quality'),
                    value: _plateQuality,
                    isExpanded: true,
                    isDense: true,
                    items: <DropdownMenuItem<String>>[
                      const DropdownMenuItem<String>(
                        value: '',
                        child: Text('بلا نوع محدّد', style: TextStyle(fontSize: 12)),
                      ),
                      for (final q in PlateQuality.values)
                        DropdownMenuItem<String>(
                          value: q.name,
                          child: Text(qualityLabelAr(q),
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        ),
                    ],
                    onChanged: (v) => setState(() => _plateQuality = v ?? ''),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextFormField(
                    controller: _purchase,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                        labelText: OS.purchasePrice, suffixText: 'DH', isDense: true),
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
                    decoration: InputDecoration(
                        labelText: ot('ثمن البيع (مرجعي)', 'Prix vente (réf.)'),
                        suffixText: 'DH',
                        isDense: true),
                    validator: (v) => (parseAmount(v ?? '') ?? -1) < 0 ? OS.requiredField : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(
                  flex: 2,
                  child: TextFormField(
                    controller: _unit,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                        labelText: ot('وحدة القياس', 'Unité'),
                        hintText: ot('قطعة، علبة، متر…', 'pièce, boîte, m…'),
                        isDense: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: Wrap(
                    spacing: 6,
                    children: <Widget>[
                      for (final u in const <String>['قطعة', 'علبة', 'متر', 'كغ', 'زوج'])
                        ActionChip(
                          label: Text(u, style: const TextStyle(fontSize: 10)),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() => _unit.text = u),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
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
                readOnly: true,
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
              children: <Widget>[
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
                    children: <Widget>[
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
            if (_error != null) ...<Widget>[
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

// ══════════════════════ إدارة الأصناف (هرمية بأي عمق) ══════════════════════

class GoodsCategoriesSheet extends StatefulWidget {
  final GoodsRepository repo;
  const GoodsCategoriesSheet({super.key, required this.repo});

  @override
  State<GoodsCategoriesSheet> createState() => _GoodsCategoriesSheetState();
}

class _GoodsCategoriesSheetState extends State<GoodsCategoriesSheet> {
  List<GoodsCategoryNode> _tree = const <GoodsCategoryNode>[];
  final Set<String> _collapsed = <String>{};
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
          decoration: InputDecoration(hintText: ot('اسم الصنف', 'Nom de la catégorie')),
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
          ? ot('صنف رئيسي جديد', 'Nouvelle catégorie')
          : ot('فرع جديد', 'Nouvelle sous-catégorie'),
    );
    if (name == null) return;
    try {
      await widget.repo.createCategory(name, parentUuid: parentUuid);
      _changed = true;
      _collapsed.remove(parentUuid);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _rename(GoodsCategory g) async {
    final name = await _promptName(
      title: ot('تعديل اسم الصنف', 'Renommer'),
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

  Future<void> _setImage(GoodsCategory g) async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.image);
      if (result.isEmpty) return;
      final path = result.first.path;
      if (path == null) return;
      final bytes = await File(path).readAsBytes();
      await widget.repo.setCategoryImage(g.uuid, bytes);
      _changed = true;
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _clearImage(GoodsCategory g) async {
    await widget.repo.setCategoryImage(g.uuid, null);
    _changed = true;
    await _load();
  }

  /// حذف آمن: إن كان في الصنف سلع، نطلب النقل إلى صنف آخر أو تركها بلا صنف.
  Future<void> _delete(GoodsCategory g) async {
    final ids = await widget.repo.descendantIds(g.uuid);
    final counts = await widget.repo.itemCounts();
    var count = 0;
    for (final id in ids) {
      count += counts[id] ?? 0;
    }
    if (!mounted) return;
    String? moveTo;
    if (count > 0) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(ot('الصنف يحتوي على سلع', 'Catégorie non vide'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
          content: Text(
            ot(
              'عدد السلع في هذا الصنف وفروعه: $count. لن تُحذف أي سلعة. اختر أين تنقلها قبل الحذف.',
              '$count article(s). Aucun ne sera supprimé.',
            ),
            style: const TextStyle(fontSize: 12, height: 1.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: Text(ot('إلغاء', 'Annuler')),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('none'),
              child: Text(ot('تركها بلا صنف', 'Sans catégorie')),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('move'),
              child: Text(ot('نقل إلى صنف آخر', 'Déplacer')),
            ),
          ],
        ),
      );
      if (choice == null || choice == 'cancel') return;
      if (choice == 'move') {
        moveTo = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (_) => CategoryPickerSheet(
            tree: _tree,
            title: ot('نقل السلع إلى صنف', 'Déplacer les articles vers'),
            excludeUuids: ids.toSet(),
          ),
        );
        if (moveTo == null) return;
      }
    } else {
      final ok = await ownerConfirm(
        context,
        '${ot('حذف الصنف', 'Supprimer')}: ${g.name}',
      );
      if (!ok) return;
    }
    try {
      await widget.repo.deleteCategory(g.uuid, moveItemsTo: moveTo);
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
    final flat = flattenCategories(_tree);
    return OwnerSheet(
      title: ot('إدارة الأصناف', 'Gérer les catégories'),
      trailing: IconButton(
        onPressed: () => _add(),
        tooltip: ot('صنف رئيسي', 'Nouvelle catégorie'),
        icon: Icon(Icons.create_new_folder_rounded, color: appEmerald(c), size: 20),
      ),
      onClose: () => Navigator.of(context).pop(_changed),
      child: _loading
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: CircularProgressIndicator()),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, style: TextStyle(color: appBad(c), fontSize: 11)),
                  ),
                Text(
                  ot('أنشئ الأصناف والفروع كما تريد، وانقل السلع بينها بأمان.',
                      'Créez vos catégories et sous-catégories librement.'),
                  style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                ),
                const SizedBox(height: 8),
                if (_tree.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(ot('لا أصناف بعد.', 'Aucune catégorie.'),
                        style: TextStyle(fontSize: 12, color: appMuted(c))),
                  )
                else
                  for (final node in flat) _row(c, node, flat),
                const SizedBox(height: 12),
                PrimaryButton(
                  label: ot('صنف رئيسي جديد', 'Nouvelle catégorie'),
                  icon: Icons.library_add_rounded,
                  onPressed: () => _add(),
                ),
              ],
            ),
    );
  }

  Widget _row(BuildContext c, GoodsCategoryNode node, List<GoodsCategoryNode> flat) {
    final depth = categoryDepth(flat, node.uuid);
    final collapsed = _collapsed.contains(node.uuid);
    return Container(
      margin: EdgeInsetsDirectional.only(start: depth * 12.0, bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: appSurfaceHigh(c),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        children: <Widget>[
          if (node.children.isNotEmpty)
            GestureDetector(
              onTap: () => setState(() {
                if (collapsed) {
                  _collapsed.remove(node.uuid);
                } else {
                  _collapsed.add(node.uuid);
                }
              }),
              child: Icon(
                collapsed ? Icons.chevron_left_rounded : Icons.expand_more_rounded,
                size: 18,
                color: appMuted(c),
              ),
            )
          else
            const SizedBox(width: 18),
          GestureDetector(
            onTap: () => _setImage(node.category),
            child: CategoryImage(
              imageB64: node.imageB64,
              size: 30,
              fallback: node.isRoot ? Icons.folder_rounded : Icons.subdirectory_arrow_left_rounded,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: node.isRoot ? FontWeight.w900 : FontWeight.w700,
                    color: appText(c),
                  ),
                ),
                if (node.children.isNotEmpty)
                  Text(
                    '${node.children.length} ${ot('فرع', 'sous-cat.')}',
                    style: TextStyle(fontSize: 8.5, color: appMuted(c)),
                  ),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: ot('فرع جديد', 'Sous-catégorie'),
            onPressed: () => _add(parentUuid: node.uuid),
            icon: Icon(Icons.add_rounded, size: 17, color: appEmerald(c)),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            icon: Icon(Icons.more_vert_rounded, size: 17, color: appMuted(c)),
            onSelected: (v) {
              switch (v) {
                case 'rename':
                  _rename(node.category);
                case 'image':
                  _setImage(node.category);
                case 'clearImage':
                  _clearImage(node.category);
                case 'delete':
                  _delete(node.category);
              }
            },
            itemBuilder: (_) => <PopupMenuEntry<String>>[
              PopupMenuItem<String>(
                  value: 'rename', child: Text(ot('تعديل الاسم', 'Renommer'))),
              PopupMenuItem<String>(
                  value: 'image', child: Text(ot('تغيير الصورة', 'Changer l\'image'))),
              PopupMenuItem<String>(
                  value: 'clearImage', child: Text(ot('إزالة الصورة', 'Retirer l\'image'))),
              PopupMenuItem<String>(
                  value: 'delete', child: Text(ot('حذف الصنف', 'Supprimer'))),
            ],
          ),
        ],
      ),
    );
  }
}

/// اختيار صنف (بأي عمق) من شجرة — يُرجع uuid أو null.
class CategoryPickerSheet extends StatelessWidget {
  final List<GoodsCategoryNode> tree;
  final String title;
  final Set<String> excludeUuids;
  const CategoryPickerSheet({
    super.key,
    required this.tree,
    required this.title,
    this.excludeUuids = const <String>{},
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    final flat = flattenCategories(tree);
    return OwnerSheet(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final node in flat)
            if (!excludeUuids.contains(node.uuid))
              ListTile(
                dense: true,
                contentPadding: EdgeInsetsDirectional.only(
                    start: categoryDepth(flat, node.uuid) * 14.0),
                leading: Icon(
                  node.isRoot ? Icons.folder_rounded : Icons.subdirectory_arrow_left_rounded,
                  size: 18,
                  color: node.isRoot ? appGold(c) : appMuted(c),
                ),
                title: Text(node.name,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800, color: appText(c))),
                onTap: () => Navigator.of(context).pop(node.uuid),
              ),
        ],
      ),
    );
  }
}
