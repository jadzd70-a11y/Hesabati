import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../data/app_database.dart';
import '../../data/goods_repository.dart';
import '../../data/owner_access.dart';
import '../../data/vehicle_brands.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';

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

// ══════════════════════ نموذج السلعة (بحسب القسم) ══════════════════════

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
  late final TextEditingController _install;
  late final TextEditingController _qty;
  late final TextEditingController _low;
  late final TextEditingController _purchaseDate;
  late final TextEditingController _desc;
  late final TextEditingController _notes;
  late final TextEditingController _cageDesign;

  final List<GoodsImageInput> _newImages = <GoodsImageInput>[];
  List<GoodsImage> _images = const <GoodsImage>[];

  late List<GoodsCategoryNode> _tree;
  String _categoryUuid = '';
  String _plateRole = '';
  String _section = GoodsSection.goods;
  String _plateQuality = '';
  String _vehicle = 'car';
  String _cageType = 'normal';
  String _brand = '';

  List<PlateTypeOption> _plateTypes = const <PlateTypeOption>[];
  List<CageTypeOption> _cageTypes = const <CageTypeOption>[];
  List<String> _brands = const <String>[];
  List<String> _suppliers = const <String>[];

  bool _saving = false;
  bool _loadingImages = false;
  String? _error;

  bool get _isNew => widget.item == null;
  bool get _isPlates => _section == GoodsSection.plates;
  bool get _isCages => _section == GoodsSection.cages;

  @override
  void initState() {
    super.initState();
    final it = widget.item;
    _name = TextEditingController(text: it?.name ?? '');
    _supplier = TextEditingController(text: it?.supplier ?? '');
    _purchase = TextEditingController(
        text: (it == null || it.purchasePrice == 0) ? '' : it.purchasePrice.toStringAsFixed(2));
    _sale = TextEditingController(
        text: (it == null || it.salePrice == 0) ? '' : it.salePrice.toStringAsFixed(2));
    _install = TextEditingController(
        text: (it == null || it.installPrice == 0) ? '' : it.installPrice.toStringAsFixed(2));
    _qty = TextEditingController(
        text: (it == null || !it.qtyDefined) ? '' : fmtNumber(it.qty));
    _low = TextEditingController(text: it == null ? '1' : fmtNumber(it.lowStock));
    _purchaseDate = TextEditingController(text: isoDate(DateTime.now()));
    _desc = TextEditingController(text: it?.description ?? '');
    _notes = TextEditingController(text: it?.notes ?? '');
    _cageDesign = TextEditingController(text: it?.cageDesign ?? '');
    _tree = widget.tree;
    _categoryUuid = it?.categoryUuid ?? '';
    _plateRole = it?.plateRole ?? '';
    _section = it?.section ?? widget.initialSection;
    _plateQuality = it?.plateQuality ?? '';
    _vehicle = (it?.vehicleType.trim().isNotEmpty ?? false) ? it!.vehicleType : 'car';
    _cageType = (it?.cageType.trim().isNotEmpty ?? false) ? it!.cageType : 'normal';
    _brand = it?.brand ?? '';
    if (it == null && _section != GoodsSection.goods && _plateRole.isEmpty) {
      _plateRole = _section == GoodsSection.cages
          ? (_vehicle == 'motorcycle' ? GoodsPlateRole.cageMoto : GoodsPlateRole.cageCar)
          : GoodsPlateRole.plate;
    }
    if (_tree.isEmpty) _loadTree();
    if (_isPlates) _loadTypes();
    if (_isCages) {
      _loadCageTypes();
      _loadBrands();
    }
    if (!_isNew) _loadImages();
  }

  @override
  void dispose() {
    _name.dispose();
    _supplier.dispose();
    _purchase.dispose();
    _sale.dispose();
    _install.dispose();
    _qty.dispose();
    _low.dispose();
    _purchaseDate.dispose();
    _desc.dispose();
    _notes.dispose();
    _cageDesign.dispose();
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

  Future<void> _loadTypes() async {
    try {
      final types = await widget.repo.plateTypes();
      if (!mounted) return;
      setState(() {
        _plateTypes = types;
        if (_plateQuality.isEmpty && types.isNotEmpty && _isNew && _isPlates) {
          _plateQuality = types.first.key;
        }
      });
    } catch (_) {}
  }

  Future<void> _loadCageTypes() async {
    try {
      final types = await widget.repo.cageTypes();
      if (!mounted) return;
      setState(() => _cageTypes = types);
    } catch (_) {}
  }

  Future<void> _loadSuppliers() async {
    try {
      final list = await widget.repo.suppliers();
      if (!mounted) return;
      setState(() => _suppliers = list);
    } catch (_) {}
  }

  Future<void> _pickSupplier() async {
    await _loadSuppliers();
    if (!mounted) return;
    final out = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SupplierPickerSheet(
        suppliers: _suppliers,
        onAdd: (name) => widget.repo.addSupplier(name),
      ),
    );
    if (out == null || !mounted) return;
    setState(() {
      _supplier.text = out;
      if (!_suppliers.contains(out)) _suppliers = <String>[..._suppliers, out];
    });
  }

  Future<void> _loadBrands() async {
    try {
      final brands = await VehicleBrandsRefresh.load(widget.repo, _vehicle);
      if (!mounted) return;
      setState(() => _brands = brands);
    } catch (_) {}
  }

  Future<void> _loadImages() async {
    setState(() => _loadingImages = true);
    try {
      final imgs = await widget.repo.images(widget.item!.uuid);
      if (!mounted) return;
      setState(() => _images = imgs);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingImages = false);
    }
  }

  String get _categoryName {
    for (final node in flattenCategories(_tree)) {
      if (node.uuid == _categoryUuid) return node.name;
    }
    return widget.item?.category ?? '';
  }

  int get _imageCount => _images.length + _newImages.length;

  Future<void> _pickImages() async {
    if (_imageCount >= GoodsRepository.maxImagesPerItem) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('الحد الأقصى ${GoodsRepository.maxImagesPerItem} صور للمنتج'),
      ));
      return;
    }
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
        if (_images.length + _newImages.length + picked.length >=
            GoodsRepository.maxImagesPerItem) {
          break;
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

  Future<void> _removeExistingImage(GoodsImage img) async {
    final ok = await _confirm('حذف هذه الصورة من المنتج؟');
    if (!ok) return;
    try {
      await widget.repo.deleteImage(img.uuid);
      await _loadImages();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<bool> _confirm(String text) async {
    final out = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(text, style: const TextStyle(fontSize: 13, height: 1.6)),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.of(c).pop(true), child: const Text('تأكيد')),
        ],
      ),
    );
    return out ?? false;
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final qtyText = _qty.text.trim();
      final draft = GoodsDraft(
        name: _name.text.trim(),
        category: _categoryName,
        categoryUuid: _categoryUuid,
        supplier: _supplier.text.trim(),
        plateRole: _plateRole,
        purchasePrice: parseAmount(_purchase.text) ?? 0,
        salePrice: parseAmount(_sale.text) ?? 0,
        installPrice: parseAmount(_install.text) ?? 0,
        qty: parseAmount(qtyText) ?? 0,
        qtyDefined: qtyText.isNotEmpty,
        lowStock: parseAmount(_low.text) ?? 0,
        section: _section,
        plateQuality: _plateQuality,
        vehicleType: _section == GoodsSection.goods ? '' : _vehicle,
        cageType: _isCages ? _cageType : '',
        brand: _isCages && _cageType == 'brand' ? _brand : '',
        cageDesign: _isCages ? _cageDesign.text.trim() : '',
        description: _desc.text,
        notes: _notes.text,
        purchaseDate: _isNew ? _purchaseDate.text.trim() : '',
      );
      if (_isNew) {
        await widget.repo.createItem(draft, images: _newImages);
      } else {
        await widget.repo.updateItem(widget.item!.uuid, draft);
        for (var i = 0; i < _newImages.length; i++) {
          await widget.repo.addImage(widget.item!.uuid, _newImages[i],
              makeMain: _images.isEmpty && i == 0);
        }
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on OwnerDeniedException catch (e) {
      setState(() => _error = e.message);
    } on HesabatiException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openTypesManager() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PlateTypesSheet(repo: widget.repo),
    );
    await _loadTypes();
    if (mounted) setState(() {});
  }

  Future<void> _pickBrand() async {
    final out = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BrandPickerSheet(brands: _brands),
    );
    if (out == null || !mounted) return;
    setState(() => _brand = out);
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final flat = flattenCategories(_tree);
    return OwnerSheet(
      title: _isNew
          ? (_isPlates
              ? 'إضافة لوحة'
              : _isCages
                  ? 'إضافة كاج'
                  : 'إضافة منتج')
          : OS.editProduct,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _sectionChips(c),
            const SizedBox(height: 16),
            _field(
              _name,
              _isPlates ? 'اسم نوع اللوحة' : (_isCages ? 'اسم الكاج' : OS.productName),
              required: true,
            ),
            if (_isPlates) ...<Widget>[
              const SizedBox(height: 14),
              _plateTypeField(c),
              const SizedBox(height: 10),
              _vehicleField(c),
              const SizedBox(height: 16),
              _usageField(c),
            ],
            if (_isCages) ...<Widget>[
              const SizedBox(height: 14),
              _cageTypeField(c),
              if (_cageType == 'brand') ...<Widget>[
                const SizedBox(height: 14),
                _brandField(c),
              ],
              const SizedBox(height: 14),
              _vehicleField(c),
              const SizedBox(height: 14),
              _field(_cageDesign, 'تصميم الكاج (اختياري)'),
            ],
            if (!_isPlates && !_isCages) ...<Widget>[
              const SizedBox(height: 16),
              _categoryField(c, flat),
            ],
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text('المورّد',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ),
            const SizedBox(height: 6),
            TextFormField(
              controller: _supplier,
              decoration: InputDecoration(
                hintText: 'اختر من القائمة أو اكتب اسم المورد',
                isDense: true,
                suffixIcon: IconButton(
                  tooltip: 'قائمة الموردين',
                  onPressed: _pickSupplier,
                  icon: const Icon(Icons.local_shipping_outlined, size: 18),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(child: _moneyField(_purchase, 'ثمن الشراء (DH)')),
                const SizedBox(width: 8),
                Expanded(child: _moneyField(_sale, 'ثمن البيع (DH)')),
              ],
            ),
            if (_isPlates) ...<Widget>[
              const SizedBox(height: 10),
              _moneyField(_install, 'ثمن التركيب (DH)'),
            ],
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(child: _qtyField(c)),
                const SizedBox(width: 8),
                Expanded(child: _numField(_low, OS.lowStockAlert)),
              ],
            ),
            const SizedBox(height: 10),
            if (_isNew) _dateField(c),
            if (_isNew) const SizedBox(height: 10),
            _descriptionFields(),
            const SizedBox(height: 14),
            _imagesSection(c),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: appBad(c), fontSize: 12)),
            ],
            const SizedBox(height: 16),
            PrimaryButton(
              label: _saving ? '…' : 'حفظ',
              icon: Icons.save_rounded,
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionChips(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ownerLabel(c, 'القسم'),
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
                  if (sec == GoodsSection.plates) {
                    _plateRole = GoodsPlateRole.plate;
                    _plateQuality = _plateTypes.isEmpty
                        ? ''
                        : (_plateQuality.isEmpty ? _plateTypes.first.key : _plateQuality);
                    if (_plateTypes.isEmpty) _loadTypes();
                  } else if (sec == GoodsSection.cages) {
                    _plateRole = PlateRoleFor.vehicle(_vehicle, _cageType, _brand);
                    _plateQuality = '';
                    if (_cageTypes.isEmpty) _loadCageTypes();
                    if (_brands.isEmpty) _loadBrands();
                  } else {
                    _plateRole = GoodsPlateRole.none;
                    _plateQuality = '';
                  }
                }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _plateTypeField(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: ownerLabel(c, 'نوعية اللوحة')),
            TextButton.icon(
              onPressed: _openTypesManager,
              icon: const Icon(Icons.tune_rounded, size: 16),
              label: const Text('إدارة الأنواع', style: TextStyle(fontSize: 10.5)),
            ),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final t in _plateTypes)
              ChoiceChip(
                label: Text(t.name, style: const TextStyle(fontSize: 10.5)),
                selected: _plateQuality == t.key,
                onSelected: (_) => setState(() {
                  _plateQuality = t.key;
                  if (_name.text.trim().isEmpty) _name.text = t.name;
                }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _vehicleField(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ownerLabel(c, 'نوع المركبة'),
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            Expanded(
              child: ChoiceChip(
                label: const Text('سيارة', style: TextStyle(fontSize: 11)),
                selected: _vehicle == 'car',
                onSelected: (_) => setState(() {
                  _vehicle = 'car';
                  _loadBrands();
                  if (_isCages) _plateRole = PlateRoleFor.vehicle(_vehicle, _cageType, _brand);
                }),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ChoiceChip(
                label: const Text('دراجة', style: TextStyle(fontSize: 11)),
                selected: _vehicle == 'motorcycle',
                onSelected: (_) => setState(() {
                  _vehicle = 'motorcycle';
                  _brand = '';
                  _loadBrands();
                  if (_isCages) _plateRole = PlateRoleFor.vehicle(_vehicle, _cageType, _brand);
                }),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _cageTypeField(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: ownerLabel(c, 'نوع الكاج')),
            TextButton.icon(
              onPressed: () async {
                await showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => CageTypesSheet(repo: widget.repo),
                );
                await _loadCageTypes();
                if (mounted) setState(() {});
              },
              icon: const Icon(Icons.tune_rounded, size: 16),
              label: const Text('إدارة الأنواع', style: TextStyle(fontSize: 10.5)),
            ),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final t in _cageTypes)
              if (t.active || t.key == _cageType)
                ChoiceChip(
                  label: Text(t.name, style: const TextStyle(fontSize: 11)),
                  selected: _cageType == t.key,
                  onSelected: (_) => setState(() {
                    _cageType = t.key;
                    if (_cageType != 'brand') _brand = '';
                    _plateRole = PlateRoleFor.vehicle(_vehicle, _cageType, _brand);
                  }),
                ),
          ],
        ),
      ],
    );
  }

  Widget _brandField(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ownerLabel(c, 'الماركة'),
        const SizedBox(height: 6),
        InkWell(
          onTap: _pickBrand,
          child: InputDecorator(
            decoration: const InputDecoration(isDense: true),
            child: Text(
              _brand.isEmpty ? 'اختر الماركة' : _brand,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: _brand.isEmpty ? appMuted(c) : appText(c),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _usageField(BuildContext c) {
    final options = _isCages
        ? const <String>[
            GoodsPlateRole.cageCar,
            GoodsPlateRole.cageMoto,
            GoodsPlateRole.cageLogo,
            GoodsPlateRole.logo,
          ]
        : const <String>[GoodsPlateRole.plate, GoodsPlateRole.extra];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ownerLabel(c, 'نوع الاستعمال في الترقيم'),
        const SizedBox(height: 6),
        InputDecorator(
      decoration: InputDecoration(
        isDense: true,
        helperText: _isCages
            ? 'يُستهلك هذا المنتج في عمليات الترقيم حسب اختيارك له فقط.'
            : '«لوحة» لنوع اللوحة، و«مادة تثبيت» للبراغي والمواد الإضافية.',
        helperMaxLines: 2,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: options.contains(_plateRole) ? _plateRole : options.first,
          isExpanded: true,
          isDense: true,
          items: <DropdownMenuItem<String>>[
            for (final role in options)
              DropdownMenuItem<String>(
                value: role,
                child: Text(GoodsPlateRole.label(role),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              ),
          ],
          onChanged: (v) => setState(() => _plateRole = v ?? options.first),
        ),
      ),
        ),
      ],
    );
  }

  Widget _categoryField(BuildContext c, List<GoodsCategoryNode> flat) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ownerLabel(c, 'الصنف / الفرع'),
        const SizedBox(height: 6),
        InputDecorator(
      decoration: InputDecoration(
        isDense: true,
        suffixIcon: IconButton(
          tooltip: 'إدارة الأصناف',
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
              child: Text('بلا صنف', style: TextStyle(fontSize: 12, color: appMuted(c))),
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
      ],
    );
  }

  Widget _field(TextEditingController ctrl, String label, {bool required = false}) {
    return TextFormField(
      controller: ctrl,
      decoration: InputDecoration(labelText: label, isDense: true),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null
          : null,
    );
  }

  Widget _moneyField(TextEditingController ctrl, String label) {
    return TextFormField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: label,
        hintText: 'اختياري',
        suffixText: 'DH',
        isDense: true,
      ),
      validator: (v) => (parseAmount(v ?? '') ?? -1) < 0 ? 'قيمة غير صحيحة' : null,
    );
  }

  Widget _numField(TextEditingController ctrl, String label) {
    return TextFormField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(labelText: label, isDense: true),
      validator: (v) => (parseAmount(v ?? '') ?? -1) < 0 ? 'قيمة غير صحيحة' : null,
    );
  }

  Widget _qtyField(BuildContext c) {
    return TextFormField(
      controller: _qty,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: 'الكمية في المخزون',
        hintText: 'فارغ = غير محددة · 0 = غير متوفر',
        isDense: true,
      ),
      validator: (v) {
        final t = (v ?? '').trim();
        if (t.isEmpty) {
          return _isNew ? null : 'الكمية مطلوبة عند التعديل';
        }
        return (parseAmount(t) ?? -1) < 0 ? 'قيمة غير صحيحة' : null;
      },
    );
  }

  Widget _dateField(BuildContext c) {
    return TextFormField(
      controller: _purchaseDate,
      textDirection: TextDirection.ltr,
      decoration: const InputDecoration(labelText: 'تاريخ الشراء', isDense: true),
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
    );
  }

  Widget _descriptionFields() {
    return Column(
      children: <Widget>[
        TextFormField(
          controller: _desc,
          maxLines: 2,
          decoration: const InputDecoration(labelText: 'الوصف', isDense: true),
        ),
        const SizedBox(height: 10),
        TextFormField(
          controller: _notes,
          maxLines: 2,
          decoration: const InputDecoration(labelText: 'ملاحظات', isDense: true),
        ),
      ],
    );
  }

  Widget _imagesSection(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: ownerLabel(c, 'الصور ($_imageCount/${GoodsRepository.maxImagesPerItem})')),
            TextButton.icon(
              onPressed: _imageCount >= GoodsRepository.maxImagesPerItem ? null : _pickImages,
              icon: const Icon(Icons.add_photo_alternate_rounded, size: 18),
              label: const Text('إضافة صور', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        if (_loadingImages)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (_imageCount == 0)
          Text('لا صور بعد — يمكنك إضافة حتى 8 صور.',
              style: TextStyle(fontSize: 10.5, color: appMuted(c)))
        else
          SizedBox(
            height: 68,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: <Widget>[
                for (final img in _images)
                  _thumb(
                    Uint8List.fromList(img.bytes),
                    onRemove: () => _removeExistingImage(img),
                  ),
                for (var i = 0; i < _newImages.length; i++)
                  _thumb(
                    Uint8List.fromList(_newImages[i].bytes),
                    onRemove: () => setState(() => _newImages.removeAt(i)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _thumb(Uint8List bytes, {required VoidCallback onRemove}) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Stack(
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(bytes, width: 64, height: 64, fit: BoxFit.cover),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: GestureDetector(
              onTap: onRemove,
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
    );
  }
}

/// اشتقاق دور الاستعمال من نوع الكاج/المركبة (يُستخدم في استمارة السلع).
class PlateRoleFor {
  const PlateRoleFor._();

  static String vehicle(String vehicle, String cageType, String brand) {
    if (cageType == 'brand' || brand.trim().isNotEmpty) return GoodsPlateRole.cageLogo;
    return vehicle == 'motorcycle' ? GoodsPlateRole.cageMoto : GoodsPlateRole.cageCar;
  }
}

/// تحميل الماركات (المعروفة + المضافة) لنوع مركبة.
class VehicleBrandsRefresh {
  const VehicleBrandsRefresh._();

  static Future<List<String>> load(GoodsRepository repo, String vehicle) async {
    final base = VehicleBrands.forVehicle(vehicle);
    try {
      final extra = await repo.extraBrands(vehicle);
      final seen = <String>{};
      final out = <String>[];
      for (final b in <String>[...base, ...extra]) {
        if (seen.add(b.toLowerCase())) out.add(b);
      }
      return out;
    } catch (_) {
      return base;
    }
  }
}

/// اختيار ماركة من قائمة قابلة للبحث.
class _BrandPickerSheet extends StatefulWidget {
  final List<String> brands;
  const _BrandPickerSheet({required this.brands});

  @override
  State<_BrandPickerSheet> createState() => _BrandPickerSheetState();
}

class _BrandPickerSheetState extends State<_BrandPickerSheet> {
  final _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.brands
        .where((b) => b.toLowerCase().contains(_q.text.trim().toLowerCase()))
        .toList(growable: false);
    return OwnerSheet(
      title: 'اختيار الماركة',
      child: Column(
        children: <Widget>[
          TextField(
            controller: _q,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'ابحث عن ماركة…',
              prefixIcon: Icon(Icons.search_rounded, size: 18),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 360,
            child: ListView.builder(
              itemCount: items.length,
              itemBuilder: (_, i) => ListTile(
                dense: true,
                title: Text(items[i], style: const TextStyle(fontSize: 12)),
                onTap: () => Navigator.of(context).pop(items[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════ إدارة أنواع اللوحات ══════════════════════

class PlateTypesSheet extends StatefulWidget {
  final GoodsRepository repo;
  const PlateTypesSheet({super.key, required this.repo});

  @override
  State<PlateTypesSheet> createState() => _PlateTypesSheetState();
}

class _PlateTypesSheetState extends State<PlateTypesSheet> {
  List<PlateTypeOption> _types = const <PlateTypeOption>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final types = await widget.repo.plateTypes();
      if (!mounted) return;
      setState(() {
        _types = types;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _add() async {
    final name = await _askName('نوع لوحة جديد');
    if (name == null) return;
    try {
      await widget.repo.addPlateType(name);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<void> _rename(PlateTypeOption t) async {
    final name = await _askName('تعديل نوع اللوحة', initial: t.name);
    if (name == null) return;
    try {
      await widget.repo.renamePlateType(t.key, name);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<void> _delete(PlateTypeOption t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: const Text(
          'حذف هذا النوع؟ المنتجات المرتبطة به تبقى في المخزون، ويُفرّغ نوعها فقط.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.of(c).pop(true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.repo.deletePlateType(t.key);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<String?> _askName(String title, {String initial = ''}) async {
    final ctrl = TextEditingController(text: initial);
    final out = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 14)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'الاسم', isDense: true),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(c).pop(), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.of(c).pop(ctrl.text.trim()), child: const Text('حفظ')),
        ],
      ),
    );
    ctrl.dispose();
    if (out == null || out.trim().isEmpty) return null;
    return out.trim();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: 'أنواع اللوحات',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'الأنواع المدمجة ثابتة، ويمكنك إضافة أنواع جديدة تظهر فوراً في '
            'استمارة اللوحة وفي استمارة الترقيم.',
            style: TextStyle(fontSize: 10.5, color: appMuted(c), height: 1.5),
          ),
          const SizedBox(height: 10),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else
            for (final t in _types)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  color: appSurfaceHigh(c),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: appBorder(c)),
                ),
                child: ListTile(
                  dense: true,
                  title: Text(t.name,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  subtitle: Text(t.builtin ? 'نوع مدمج' : 'نوع مضاف',
                      style: TextStyle(fontSize: 9.5, color: appMuted(c))),
                  trailing: t.builtin
                      ? Icon(Icons.lock_outline_rounded, size: 16, color: appMuted(c))
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              tooltip: 'تعديل',
                              onPressed: () => _rename(t),
                              icon: const Icon(Icons.edit_outlined, size: 18),
                            ),
                            IconButton(
                              tooltip: 'حذف',
                              onPressed: () => _delete(t),
                              icon: const Icon(Icons.delete_outline_rounded, size: 18),
                            ),
                          ],
                        ),
                ),
              ),
          const SizedBox(height: 8),
          PrimaryButton(
            label: 'إضافة نوع لوحة',
            icon: Icons.add_rounded,
            onPressed: _add,
          ),
        ],
      ),
    );
  }
}


// ══════════════════════ إدارة أنواع الكاج ══════════════════════

class CageTypesSheet extends StatefulWidget {
  final GoodsRepository repo;
  const CageTypesSheet({super.key, required this.repo});

  @override
  State<CageTypesSheet> createState() => _CageTypesSheetState();
}

class _CageTypesSheetState extends State<CageTypesSheet> {
  List<CageTypeOption> _types = const <CageTypeOption>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final types = await widget.repo.cageTypes();
      if (!mounted) return;
      setState(() {
        _types = types;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<String?> _askName(String title, {String initial = ''}) async {
    final ctrl = TextEditingController(text: initial);
    final out = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 14)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'الاسم', isDense: true),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(c).pop(), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.of(c).pop(ctrl.text.trim()), child: const Text('حفظ')),
        ],
      ),
    );
    ctrl.dispose();
    if (out == null || out.trim().isEmpty) return null;
    return out.trim();
  }

  Future<void> _add() async {
    final name = await _askName('نوع كاج جديد');
    if (name == null) return;
    try {
      await widget.repo.addCageType(name);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<void> _rename(CageTypeOption t) async {
    final name = await _askName('تعديل نوع الكاج', initial: t.name);
    if (name == null) return;
    try {
      await widget.repo.renameCageType(t.key, name);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<void> _toggle(CageTypeOption t) async {
    try {
      await widget.repo.setCageTypeActive(t.key, !t.active);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<void> _delete(CageTypeOption t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: const Text(
          'حذف هذا النوع؟ لا يمكن حذف نوع مستعمل في منتجات موجودة.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.of(c).pop(true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.repo.deleteCageType(t.key);
      await _load();
    } catch (e) {
      _snack('$e');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: 'أنواع الكاج',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'الأنواع المدمجة (عادي/كرومي/ماركات) تبقى دائماً. الأنواع المضافة يمكن '
            'تعطيلها أو حذفها إن لم تكن مستعملة، دون التأثير على أي منتج.',
            style: TextStyle(fontSize: 10.5, color: appMuted(c), height: 1.5),
          ),
          const SizedBox(height: 10),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else
            for (final t in _types)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  color: appSurfaceHigh(c),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: appBorder(c)),
                ),
                child: ListTile(
                  dense: true,
                  title: Text(t.name,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  subtitle: Text(
                    t.builtin
                        ? 'نوع مدمج'
                        : (t.active ? 'نوع مضاف · مفعّل' : 'نوع مضاف · معطّل'),
                    style: TextStyle(fontSize: 9.5, color: appMuted(c)),
                  ),
                  trailing: t.builtin
                      ? Icon(Icons.lock_outline_rounded, size: 16, color: appMuted(c))
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              tooltip: t.active ? 'تعطيل' : 'تفعيل',
                              onPressed: () => _toggle(t),
                              icon: Icon(
                                t.active
                                    ? Icons.toggle_on_rounded
                                    : Icons.toggle_off_rounded,
                                size: 20,
                              ),
                            ),
                            IconButton(
                              tooltip: 'تعديل',
                              onPressed: () => _rename(t),
                              icon: const Icon(Icons.edit_outlined, size: 18),
                            ),
                            IconButton(
                              tooltip: 'حذف',
                              onPressed: () => _delete(t),
                              icon: const Icon(Icons.delete_outline_rounded, size: 18),
                            ),
                          ],
                        ),
                ),
              ),
          const SizedBox(height: 8),
          PrimaryButton(
            label: 'إضافة نوع كاج',
            icon: Icons.add_rounded,
            onPressed: _add,
          ),
        ],
      ),
    );
  }
}

// ══════════════════════ اختيار/إضافة مورد ══════════════════════

class _SupplierPickerSheet extends StatefulWidget {
  final List<String> suppliers;
  final Future<String> Function(String name) onAdd;
  const _SupplierPickerSheet({required this.suppliers, required this.onAdd});

  @override
  State<_SupplierPickerSheet> createState() => _SupplierPickerSheetState();
}

class _SupplierPickerSheetState extends State<_SupplierPickerSheet> {
  late final TextEditingController _q;
  List<String> _suppliers = const <String>[];

  @override
  void initState() {
    super.initState();
    _q = TextEditingController();
    _suppliers = widget.suppliers;
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _addNew() async {
    final name = _q.text.trim();
    if (name.isEmpty) return;
    try {
      final saved = await widget.onAdd(name);
      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final q = _q.text.trim().toLowerCase();
    final items =
        _suppliers.where((s) => s.toLowerCase().contains(q)).toList(growable: false);
    return OwnerSheet(
      title: 'الموردون',
      child: Column(
        children: <Widget>[
          TextField(
            controller: _q,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'ابحث أو اكتب اسم مورد جديد…',
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
              isDense: true,
              suffixIcon: _q.text.trim().isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'إضافة مورد',
                      onPressed: _addNew,
                      icon: const Icon(Icons.add_rounded, size: 20),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 340,
            child: items.isEmpty
                ? Center(
                    child: Text(
                      'لا مورد مطابق. اكتب اسماً ثم اضغط + لإضافته.',
                      style: TextStyle(fontSize: 11, color: appMuted(c)),
                    ),
                  )
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (_, i) => ListTile(
                      dense: true,
                      title: Text(items[i], style: const TextStyle(fontSize: 12)),
                      onTap: () => Navigator.of(context).pop(items[i]),
                    ),
                  ),
          ),
        ],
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
