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
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'goods_forms.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';

String qualityLabelAr(PlateQuality q) => switch (q) {
      PlateQuality.frenchLayer => ot('طبع قشر فرنسية', 'Pellicule FR'),
      PlateQuality.germanLayer => ot('طبع قشر ألمانية', 'Pellicule DE'),
      PlateQuality.germanPaint => ot('صباغة ألمانية', 'Peinture DE'),
      PlateQuality.frenchPaint => ot('صباغة فرنسية', 'Peinture FR'),
    };

String vehicleLabelAr(PlateVehicle v) => switch (v) {
      PlateVehicle.car => ot('لوحة سيارة', 'Voiture'),
      PlateVehicle.motorcycle => ot('لوحة دراجة نارية', 'Moto'),
    };

String cageLabelAr(PlateCage g) => switch (g) {
      PlateCage.none => ot('بدون كاج', 'Sans cage'),
      PlateCage.carNormal => ot('كاج سيارة', 'Cage voiture'),
      PlateCage.motorcycleNormal => ot('كاج دراجة', 'Cage moto'),
      PlateCage.logo => ot('كاج بلوغو', 'Cage logo'),
    };

IconData cageIcon(PlateCage g) => switch (g) {
      PlateCage.none => Icons.do_not_disturb_alt_rounded,
      PlateCage.carNormal => Icons.directions_car_filled_rounded,
      PlateCage.motorcycleNormal => Icons.two_wheeler_rounded,
      PlateCage.logo => Icons.workspace_premium_rounded,
    };

/// محرّر عملية الترقيم — نفس تصميم المرجع: تبويب المركبة، معاينة اللوحة،
/// نوع اللوحة (عادية/بلوغو)، الكاج، خدمة التركيب، مواد من المخزون، وحساب السعر.
class PlateJobEditor extends StatefulWidget {
  final PlatesRepository repo;
  final PlateJob? job;
  final PlateVehicle initialVehicle;
  final bool embedded;

  /// يُستدعى بعد الحفظ بنجاح (نجاح العملية).
  final void Function()? onSaved;

  const PlateJobEditor({
    super.key,
    required this.repo,
    this.job,
    this.initialVehicle = PlateVehicle.car,
    this.embedded = true,
    this.onSaved,
  });

  @override
  State<PlateJobEditor> createState() => PlateJobEditorState();
}

class PlateJobEditorState extends State<PlateJobEditor> {
  final _form = GlobalKey<FormState>();

  late final TextEditingController _name;
  late final TextEditingController _cin;
  late final TextEditingController _digits;
  late final TextEditingController _letters;
  late final TextEditingController _latin;
  late final TextEditingController _prefecture;
  late final TextEditingController _total;
  late final TextEditingController _paid;
  late final TextEditingController _notes;

  late PlateVehicle _vehicle;
  late PlateKind _kind;
  late PlateCage _cage;
  String _logoUuid = '';
  bool _installation = false;
  bool _allowNegative = false;
  late PlateQuality _quality;
  late DateTime _date;

  List<PlateLogo> _logos = const <PlateLogo>[];
  List<GoodsItem> _goods = const <GoodsItem>[];
  final Map<String, double> _materials = <String, double>{};

  bool _saving = false;
  bool _loaded = false;
  bool _showDetails = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final j = widget.job;
    _name = TextEditingController(text: j?.customerName ?? '');
    _cin = TextEditingController(text: j?.cin ?? '');
    _digits = TextEditingController(text: j?.plateDigits ?? '');
    _letters = TextEditingController(text: j?.plateLetters ?? '');
    _latin = TextEditingController(text: j?.plateLatin ?? '');
    _prefecture = TextEditingController(text: j?.platePrefecture ?? '');
    _total = TextEditingController(text: j == null ? '' : j.total.toStringAsFixed(2));
    _paid = TextEditingController(text: j == null ? '' : j.paid.toStringAsFixed(2));
    _notes = TextEditingController(text: j?.notes ?? '');
    _vehicle = j?.vehicle ?? widget.initialVehicle;
    _kind = j?.plateKind ?? PlateKind.normal;
    _cage = j?.cage ?? PlateCage.none;
    _logoUuid = j?.logoUuid ?? '';
    _installation = j?.installation ?? false;
    _allowNegative = j?.allowNegative ?? false;
    _quality = j?.quality ?? PlateQuality.frenchLayer;
    _date = j == null ? DateTime.now() : parseIso(j.date);
    _showDetails = j != null;
    _loadExtras();
  }

  @override
  void dispose() {
    _name.dispose();
    _cin.dispose();
    _digits.dispose();
    _letters.dispose();
    _latin.dispose();
    _prefecture.dispose();
    _total.dispose();
    _paid.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// إعادة تحميل اللوغوهات/المواد (بعد تغيير الإعدادات).
  Future<void> reload() => _loadExtras();

  Future<void> _loadExtras() async {
    try {
      final logos = await widget.repo.logos();
      final goods = await GoodsRepository(widget.repo.service, ownerUid: widget.repo.ownerUid)
          .list(limit: 400);
      final materials = widget.job == null
          ? const <PlateMaterial>[]
          : await widget.repo.materials(widget.job!.uuid);
      if (!mounted) return;
      setState(() {
        _logos = logos;
        _goods = goods;
        _materials.clear();
        for (final m in materials) {
          _materials[m.goodsUuid] = m.qty;
        }
        _loaded = true;
      });
      // لوغو افتراضي حسب نوع المركبة إن لم يُحدَّد بعد.
      if (_logoUuid.isEmpty) {
        final def = await widget.repo.defaultLogo(_vehicle);
        if (def != null && mounted) setState(() => _logoUuid = def.uuid);
      }
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  double get _totalVal => parseAmount(_total.text) ?? 0;
  double get _paidVal => parseAmount(_paid.text) ?? 0;

  double get _materialsCost {
    var sum = 0.0;
    for (final entry in _materials.entries) {
      GoodsItem? item;
      for (final g in _goods) {
        if (g.uuid == entry.key) item = g;
      }
      if (item == null) continue;
      sum += item.purchasePrice * entry.value;
    }
    return sum;
  }

  PlateLogo? get _selectedLogo {
    for (final l in _logos) {
      if (l.uuid == _logoUuid) return l;
    }
    return null;
  }

  String? get _logoB64 => _selectedLogo?.dataB64;

  /// يُستدعى من الصفحة عند تبديل تبويب المركبة.
  void setVehicle(PlateVehicle v) {
    if (_vehicle == v) return;
    setState(() {
      _vehicle = v;
      if (!PlateCage.forVehicle(v).contains(_cage)) _cage = PlateCage.none;
      final def = _logos.where((l) => v == PlateVehicle.car ? l.isDefaultCar : l.isDefaultMoto);
      if (def.isNotEmpty) _logoUuid = def.first.uuid;
    });
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) {
      setState(() => _showDetails = true);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final draft = PlateJobDraft(
        date: isoDate(_date),
        customerName: _name.text.trim(),
        cin: _cin.text.trim(),
        plateNo: '',
        quality: _quality,
        total: _totalVal,
        paid: _paidVal,
        notes: _notes.text,
        vehicle: _vehicle,
        plateDigits: _digits.text.trim(),
        plateLetters: _letters.text.trim(),
        plateLatin: _latin.text.trim(),
        platePrefecture: _prefecture.text.trim(),
        cage: _cage,
        installation: _installation,
        plateKind: _kind,
        logoUuid: _logoUuid,
        allowNegative: _allowNegative,
        materials: <PlateMaterialDraft>[
          for (final e in _materials.entries)
            if (e.value > 0) PlateMaterialDraft(goodsUuid: e.key, qty: e.value),
        ],
      );
      if (widget.job == null) {
        await widget.repo.createJob(draft);
      } else {
        await widget.repo.updateJob(widget.job!.uuid, draft);
      }
      if (!mounted) return;
      widget.onSaved?.call();
    } on OwnerDeniedException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addMaterial() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MaterialPicker(goods: _goods),
    );
    if (picked == null) return;
    setState(() => _materials[picked] = (_materials[picked] ?? 0) + 1);
  }

  Future<void> _newMaterial() async {
    if (widget.repo.ownerUid == null) return;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GoodsFormSheet(
        repo: GoodsRepository(widget.repo.service, ownerUid: widget.repo.ownerUid),
      ),
    );
    if (saved == true) {
      final goods = await GoodsRepository(widget.repo.service, ownerUid: widget.repo.ownerUid)
          .list(limit: 400);
      if (mounted) setState(() => _goods = goods);
    }
  }

  Future<void> _priceQuote() async {
    final result = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PlatePriceSheet(materialsCost: _materialsCost),
    );
    if (result == null) return;
    setState(() {
      _total.text = result.toStringAsFixed(2);
      _showDetails = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _vehicleTabs(c),
          const SizedBox(height: 12),
          _previewCard(c),
          const SizedBox(height: 12),
          _plateKindCard(c),
          const SizedBox(height: 12),
          _cageCard(c),
          const SizedBox(height: 12),
          _installationCard(c),
          const SizedBox(height: 12),
          _materialsCard(c),
          const SizedBox(height: 12),
          _detailsCard(c),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _priceQuote,
                  icon: const Icon(Icons.calculate_rounded, size: 18),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kEmerald,
                    side: BorderSide(color: appGold(c), width: 1.2),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  label: Text(
                    ot('حساب السعر', 'Calculer le prix'),
                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: PrimaryButton(
                  label: _saving
                      ? '…'
                      : (widget.job == null
                          ? ot('حفظ العملية', 'Enregistrer')
                          : ot('حفظ التعديلات', 'Mettre à jour')),
                  icon: Icons.save_rounded,
                  onPressed: _saving ? null : _save,
                ),
              ),
            ],
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: appBad(c), fontSize: 12)),
          ],
        ],
      ),
    );
  }

  // ─────────────────────────── التبويبات ───────────────────────────

  Widget _vehicleTabs(BuildContext c) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _tab(
              c,
              label: ot('لوحة سيارة', 'Voiture'),
              icon: Icons.directions_car_filled_rounded,
              active: _vehicle == PlateVehicle.car,
              onTap: () => setVehicle(PlateVehicle.car),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _tab(
              c,
              label: ot('لوحة دراجة نارية', 'Moto'),
              icon: Icons.two_wheeler_rounded,
              active: _vehicle == PlateVehicle.motorcycle,
              onTap: () => setVehicle(PlateVehicle.motorcycle),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tab(
    BuildContext c, {
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(icon, size: 17, color: active ? kGoldLight : appMuted(c)),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: active ? kGoldLight : appText(c),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────── المعاينة ───────────────────────────

  Widget _previewCard(BuildContext c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
      ),
      child: Column(
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(Icons.visibility_rounded, size: 16, color: appGold(c)),
              const SizedBox(width: 6),
              Text(
                ot('معاينة اللوحة', 'Aperçu de la plaque'),
                style: TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: MoroccanPlateBadge(
              vehicle: _vehicle,
              digits: _digits.text,
              letters: _letters.text,
              latin: _latin.text,
              prefecture: _prefecture.text,
              cage: _cage,
              plateLogo: _kind == PlateKind.logo,
              logoB64: _logoB64,
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────── نوع اللوحة ───────────────────────────

  Widget _plateKindCard(BuildContext c) {
    return _card(
      c,
      icon: Icons.directions_car_filled_rounded,
      title: ot('نوع اللوحة', 'Type de plaque'),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _radioOption(
                  c,
                  label: ot('عادية', 'Normale'),
                  active: _kind == PlateKind.normal,
                  onTap: () => setState(() => _kind = PlateKind.normal),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _radioOption(
                  c,
                  label: ot('بلوغو', 'Logo'),
                  icon: Icons.workspace_premium_rounded,
                  active: _kind == PlateKind.logo,
                  onTap: () => setState(() => _kind = PlateKind.logo),
                ),
              ),
            ],
          ),
          if (_kind == PlateKind.logo) ...<Widget>[
            const SizedBox(height: 10),
            _logoRow(c),
          ],
        ],
      ),
    );
  }

  Widget _radioOption(
    BuildContext c, {
    required String label,
    required bool active,
    required VoidCallback onTap,
    IconData? icon,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Row(
        children: <Widget>[
          Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: active ? appEmerald(c) : appBorder(c),
                width: 2,
              ),
            ),
            alignment: Alignment.center,
            child: active
                ? Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: appEmerald(c),
                    ),
                  )
                : null,
          ),
          const SizedBox(width: 7),
          if (icon != null) ...<Widget>[
            Icon(icon, size: 15, color: appGold(c)),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: appText(c),
            ),
          ),
        ],
      ),
    );
  }

  Widget _logoRow(BuildContext c) {
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: <Widget>[
          for (final logo in _logos)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: GestureDetector(
                onTap: () => setState(() => _logoUuid = logo.uuid),
                child: Container(
                  width: 76,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: appSurfaceHigh(c),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _logoUuid == logo.uuid ? appGold(c) : appBorder(c),
                      width: _logoUuid == logo.uuid ? 1.8 : 1,
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      _logoThumb(logo, size: 24),
                      const SizedBox(height: 2),
                      Text(
                        logo.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 8.5, color: appMuted(c)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 4),
            child: GestureDetector(
              onTap: _manageLogos,
              child: Container(
                width: 76,
                decoration: BoxDecoration(
                  color: appSurfaceHigh(c),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: appBorder(c)),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(Icons.add_photo_alternate_rounded, size: 18, color: appEmerald(c)),
                    const SizedBox(height: 2),
                    Text(
                      ot('إدارة اللوغو', 'Gérer'),
                      style: TextStyle(fontSize: 8.5, color: appMuted(c)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _logoThumb(PlateLogo logo, {double size = 32}) {
    Uint8List? bytes;
    try {
      bytes = logo.dataB64.isEmpty ? null : base64Decode(logo.dataB64);
    } catch (_) {
      bytes = null;
    }
    if (bytes == null) {
      return Icon(Icons.workspace_premium_rounded, size: size, color: appGold(context));
    }
    return Image.memory(bytes, width: size, height: size, fit: BoxFit.contain, gaplessPlayback: true);
  }

  Future<void> _manageLogos() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PlateSettingsSheet(repo: widget.repo),
    );
    final logos = await widget.repo.logos();
    if (!mounted) return;
    setState(() {
      _logos = logos;
      if (_logoUuid.isEmpty && logos.isNotEmpty) {
        final def = logos.where((l) => l.isDefaultCar || l.isDefaultMoto);
        if (def.isNotEmpty) _logoUuid = def.first.uuid;
      }
    });
  }

  // ─────────────────────────── الكاج ───────────────────────────

  Widget _cageCard(BuildContext c) {
    return _card(
      c,
      icon: Icons.shield_rounded,
      title: ot('الكاج', 'Cage'),
      child: Row(
        children: <Widget>[
          for (final g in PlateCage.values) ...<Widget>[
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _cage = g),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                  decoration: BoxDecoration(
                    color: _cage == g ? appEmerald(c) : appSurfaceHigh(c),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _cage == g ? appGold(c) : appBorder(c),
                      width: _cage == g ? 1.4 : 1,
                    ),
                  ),
                  child: Column(
                    children: <Widget>[
                      Icon(cageIcon(g), size: 18,
                          color: _cage == g ? kGoldLight : appMuted(c)),
                      const SizedBox(height: 4),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          cageLabelAr(g),
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w900,
                            color: _cage == g ? kGoldLight : appText(c),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (g != PlateCage.values.last) const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }

  Widget _installationCard(BuildContext c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.handyman_rounded, size: 17, color: appGold(c)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              ot('خدمة التركيب', 'Service de pose'),
              style: TextStyle(
                  fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
            ),
          ),
          Switch.adaptive(
            value: _installation,
            activeColor: kEmerald,
            onChanged: (v) => setState(() => _installation = v),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────── المواد ───────────────────────────

  Widget _materialsCard(BuildContext c) {
    return _card(
      c,
      icon: Icons.inventory_2_rounded,
      title: ot('مواد مستعملة من المخزون', 'Matériaux du stock'),
      trailing: TextButton.icon(
        onPressed: _addMaterial,
        icon: const Icon(Icons.add_rounded, size: 16),
        label: Text(
          ot('إضافة مادة', 'Ajouter'),
          style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_materials.isEmpty)
            Text(
              ot('لا مواد مرتبطة بهذه العملية.', 'Aucun matériau lié.'),
              style: TextStyle(fontSize: 11, color: appMuted(c)),
            )
          else
            for (final entry in _materials.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _materialRow(c, entry.key, entry.value),
              ),
          if (_materials.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                Text(
                  '${ot('تكلفة المواد', 'Coût matériaux')}: ',
                  style: TextStyle(fontSize: 11, color: appMuted(c), fontWeight: FontWeight.w700),
                ),
                Text(
                  fmtMoney(_materialsCost),
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w900, color: appEmerald(c)),
                ),
              ],
            ),
            Row(
              children: <Widget>[
                Checkbox(
                  value: _allowNegative,
                  activeColor: kEmerald,
                  visualDensity: VisualDensity.compact,
                  onChanged: (v) => setState(() => _allowNegative = v ?? false),
                ),
                Expanded(
                  child: Text(
                    ot('السماح باستهلاك أكثر من المتوفر (مخزون سالب)',
                        'Autoriser un stock négatif'),
                    style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                  ),
                ),
              ],
            ),
          ],
          if (_goods.isEmpty)
            TextButton.icon(
              onPressed: _newMaterial,
              icon: const Icon(Icons.add_box_rounded, size: 16),
              label: Text(
                ot('إضافة سلعة إلى المخزون أولاً', 'Ajouter un article au stock'),
                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800),
              ),
            ),
        ],
      ),
    );
  }

  Widget _materialRow(BuildContext c, String goodsUuid, double qty) {
    GoodsItem? found;
    for (final g in _goods) {
      if (g.uuid == goodsUuid) found = g;
    }
    final item = found;
    final name = item?.name ?? ot('مادة محذوفة', 'Article supprimé');
    final available = item?.qty ?? 0;
    final maxQty = _allowNegative ? double.infinity : available;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: appSurfaceHigh(c),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.inventory_2_rounded, size: 15, color: appGold(c)),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: appText(c)),
                ),
                Text(
                  '${ot('المتوفر', 'Dispo')}: ${fmtNumber(available)}',
                  style: TextStyle(fontSize: 9, color: appMuted(c)),
                ),
              ],
            ),
          ),
          _stepButton(c, Icons.remove_rounded, () {
            setState(() {
              final next = (qty - 1);
              if (next <= 0) {
                _materials.remove(goodsUuid);
              } else {
                _materials[goodsUuid] = next;
              }
            });
          }),
          Container(
            constraints: const BoxConstraints(minWidth: 34),
            alignment: Alignment.center,
            child: Text(
              fmtNumber(qty),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: appText(c)),
            ),
          ),
          _stepButton(c, Icons.add_rounded, () {
            if (qty + 1 > maxQty + 0.0001) {
              setState(() => _error =
                  ot('الكمية المتوفرة لا تكفي (فعّل السماح بالمخزون السالب)',
                      'Stock insuffisant'));
              return;
            }
            setState(() => _materials[goodsUuid] = qty + 1);
          }),
        ],
      ),
    );
  }

  Widget _stepButton(BuildContext c, IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: appSurface(c),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: appBorder(c)),
        ),
        child: Icon(icon, size: 14, color: appEmerald(c)),
      ),
    );
  }

  // ─────────────────────────── بيانات العملية ───────────────────────────

  Widget _detailsCard(BuildContext c) {
    return Container(
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
      ),
      child: Column(
        children: <Widget>[
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => _showDetails = !_showDetails),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                children: <Widget>[
                  Icon(Icons.person_rounded, size: 17, color: appGold(c)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      ot('بيانات العملية والزبون', 'Détails de l\'opération'),
                      style: TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
                    ),
                  ),
                  Icon(
                    _showDetails ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 20,
                    color: appMuted(c),
                  ),
                ],
              ),
            ),
          ),
          if (_showDetails)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OwnerDateField(
                          date: _date,
                          onChanged: (d) => setState(() => _date = d),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: InputDecorator(
                          decoration: InputDecoration(
                              labelText: OS.quality, isDense: true),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<PlateQuality>(
                              value: _quality,
                              isExpanded: true,
                              isDense: true,
                              items: <DropdownMenuItem<PlateQuality>>[
                                for (final q in PlateQuality.values)
                                  DropdownMenuItem<PlateQuality>(
                                    value: q,
                                    child: Text(
                                      qualityLabelAr(q),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 11.5, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                              ],
                              onChanged: (v) =>
                                  setState(() => _quality = v ?? PlateQuality.frenchLayer),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        flex: 4,
                        child: TextFormField(
                          controller: _digits,
                          keyboardType: TextInputType.number,
                          inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                          textDirection: TextDirection.ltr,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: ot('أرقام اللوحة', 'Chiffres'),
                            isDense: true,
                          ),
                          validator: (v) =>
                              (v ?? '').trim().isEmpty ? OS.requiredField : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: TextFormField(
                          controller: _letters,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: ot('الحروف', 'Lettres'),
                            hintText: 'أ ب ج',
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        flex: 3,
                        child: TextFormField(
                          controller: _latin,
                          textDirection: TextDirection.ltr,
                          textCapitalization: TextCapitalization.characters,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: ot('الحروف اللاتينية', 'Lettres latines'),
                            hintText: 'A B C',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextFormField(
                          controller: _prefecture,
                          textDirection: TextDirection.ltr,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: ot('العمالة', 'Préfecture'),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextFormField(
                          controller: _name,
                          decoration: InputDecoration(
                              labelText: OS.customer, isDense: true),
                          validator: (v) =>
                              (v == null || v.trim().isEmpty) ? OS.requiredField : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextFormField(
                          controller: _cin,
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(labelText: OS.cin, isDense: true),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextFormField(
                          controller: _total,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                          textDirection: TextDirection.ltr,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                              labelText: OS.total, suffixText: 'DH', isDense: true),
                          validator: (v) =>
                              (parseAmount(v ?? '') ?? -1) < 0 ? OS.requiredField : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextFormField(
                          controller: _paid,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                          textDirection: TextDirection.ltr,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                              labelText: OS.paidAmount, suffixText: 'DH', isDense: true),
                          validator: (v) {
                            final n = parseAmount(v ?? '');
                            if (n == null || n < 0) return OS.requiredField;
                            if (n > _totalVal + 0.005) {
                              return ot('يتجاوز الإجمالي', 'Dépasse le total');
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _notes,
                    maxLines: 2,
                    decoration: InputDecoration(labelText: OS.notes, isDense: true),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(
    BuildContext c, {
    required IconData icon,
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 16, color: appGold(c)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

/// اختيار مادة من مخزون السلع مع إظهار المتوفر.
class _MaterialPicker extends StatefulWidget {
  final List<GoodsItem> goods;
  const _MaterialPicker({required this.goods});

  @override
  State<_MaterialPicker> createState() => _MaterialPickerState();
}

class _MaterialPickerState extends State<_MaterialPicker> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final q = _search.text.trim();
    final items = widget.goods
        .where((g) => q.isEmpty || g.name.contains(q))
        .toList(growable: false);
    return OwnerSheet(
      title: ot('اختيار مادة من المخزون', 'Choisir un article du stock'),
      child: Column(
        children: <Widget>[
          TextField(
            controller: _search,
            autofocus: true,
            decoration: InputDecoration(
              hintText: OS.searchGoodsShort,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text(ot('لا نتائج', 'Aucun résultat'),
                  style: TextStyle(fontSize: 12, color: appMuted(c))),
            )
          else
            for (final g in items)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.inventory_2_rounded, size: 18, color: appEmerald(c)),
                title: Text(g.name,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: appText(c))),
                subtitle: Text(
                  '${ot('المتوفر', 'Dispo')}: ${fmtNumber(g.qty)} · ${fmtMoney(g.purchasePrice)}',
                  style: TextStyle(fontSize: 10, color: appMuted(c)),
                ),
                trailing: Icon(Icons.add_circle_rounded, color: appGold(c), size: 20),
                onTap: () => Navigator.of(context).pop(g.uuid),
              ),
        ],
      ),
    );
  }
}

/// حساب سعر مقترح من تكلفة المواد + اليد العاملة + الهامش.
class PlatePriceSheet extends StatefulWidget {
  final double materialsCost;
  const PlatePriceSheet({super.key, required this.materialsCost});

  @override
  State<PlatePriceSheet> createState() => _PlatePriceSheetState();
}

class _PlatePriceSheetState extends State<PlatePriceSheet> {
  late final TextEditingController _labor = TextEditingController(text: '0');
  double _margin = 30;

  @override
  void dispose() {
    _labor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final labor = parseAmount(_labor.text) ?? 0;
    final quote = PlatesRepository.quote(
      materialsCost: widget.materialsCost,
      labor: labor,
      marginPercent: _margin,
    );
    return OwnerSheet(
      title: ot('حساب السعر', 'Calcul du prix'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _line(c, ot('تكلفة المواد', 'Coût matériaux'), fmtMoney(widget.materialsCost)),
          const SizedBox(height: 8),
          TextField(
            controller: _labor,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
            textDirection: TextDirection.ltr,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: ot('اليد العاملة / مصاريف', 'Main d\'œuvre'),
              suffixText: 'DH',
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '${ot('الهامش', 'Marge')}: ${_margin.toStringAsFixed(0)}%',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: appText(c)),
          ),
          Slider(
            value: _margin,
            min: 0,
            max: 100,
            divisions: 20,
            activeColor: kEmerald,
            label: '${_margin.toStringAsFixed(0)}%',
            onChanged: (v) => setState(() => _margin = v),
          ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: appGoldHairline(c)),
            ),
            child: Row(
              children: <Widget>[
                Text(ot('السعر المقترح', 'Prix suggéré'),
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800, color: appMuted(c))),
                const Spacer(),
                Text(
                  fmtMoney(quote.suggested),
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w900, color: appEmerald(c)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          PrimaryButton(
            label: ot('استخدام هذا السعر', 'Utiliser ce prix'),
            icon: Icons.check_rounded,
            onPressed: () => Navigator.of(context).pop(quote.suggested),
          ),
        ],
      ),
    );
  }

  Widget _line(BuildContext c, String label, String value) {
    return Row(
      children: <Widget>[
        Text(label, style: TextStyle(fontSize: 11.5, color: appMuted(c))),
        const Spacer(),
        Text(value,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: appText(c))),
      ],
    );
  }
}

/// إعدادات لوحة الترقيم: اللوغوهات (إضافة/تعديل/حذف + افتراضي للسيارة/الدراجة).
class PlateSettingsSheet extends StatefulWidget {
  final PlatesRepository repo;
  const PlateSettingsSheet({super.key, required this.repo});

  @override
  State<PlateSettingsSheet> createState() => _PlateSettingsSheetState();
}

class _PlateSettingsSheetState extends State<PlateSettingsSheet> {
  List<PlateLogo> _logos = const <PlateLogo>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final logos = await widget.repo.logos();
      if (!mounted) return;
      setState(() {
        _logos = logos;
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

  Future<void> _addLogo() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.image);
      if (result.isEmpty) return;
      final file = result.first;
      final path = file.path;
      if (path == null) return;
      final bytes = await File(path).readAsBytes();
      if (!mounted) return;
      final nameCtrl = TextEditingController(text: file.name.split('.').first);
      var makeCar = true;
      var makeMoto = false;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: Text(ot('لوغو جديد', 'Nouveau logo'),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: ot('الاسم', 'Nom'), isDense: true),
                ),
                CheckboxListTile(
                  value: makeCar,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: kEmerald,
                  title: const Text('افتراضي للسيارات', style: TextStyle(fontSize: 12)),
                  onChanged: (v) => setLocal(() => makeCar = v ?? false),
                ),
                CheckboxListTile(
                  value: makeMoto,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: kEmerald,
                  title: const Text('افتراضي للدراجات', style: TextStyle(fontSize: 12)),
                  onChanged: (v) => setLocal(() => makeMoto = v ?? false),
                ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: Text(ot('إلغاء', 'Annuler'))),
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: Text(ot('إضافة', 'Ajouter'))),
            ],
          ),
        ),
      );
      if (ok != true) return;
      final uuid = await widget.repo.addLogo(
        name: nameCtrl.text,
        bytes: bytes,
      );
      if (makeCar) await widget.repo.setDefaultLogo(uuid, PlateVehicle.car);
      if (makeMoto) await widget.repo.setDefaultLogo(uuid, PlateVehicle.motorcycle);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _rename(PlateLogo logo) async {
    final ctrl = TextEditingController(text: logo.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ot('تعديل اسم اللوغو', 'Renommer'),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
        content: TextField(controller: ctrl, autofocus: true),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(), child: Text(ot('إلغاء', 'Annuler'))),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
              child: Text(ot('حفظ', 'Enregistrer'))),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == logo.name) return;
    try {
      await widget.repo.renameLogo(logo.uuid, name);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _delete(PlateLogo logo) async {
    final ok = await ownerConfirm(
      context,
      '${ot('حذف اللوغو', 'Supprimer le logo')}: ${logo.name}',
    );
    if (!ok) return;
    await widget.repo.deleteLogo(logo.uuid);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: ot('إعدادات لوحة الترقيم', 'Paramètres des plaques'),
      trailing: IconButton(
        onPressed: _addLogo,
        tooltip: ot('إضافة لوغو', 'Ajouter un logo'),
        icon: Icon(Icons.add_photo_alternate_rounded, color: appEmerald(c), size: 20),
      ),
      child: _loading
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: CircularProgressIndicator()),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  ot('اللوغوهات المستعملة في اللوحة وكاج بلوغو. يمكنك تعيين لوغو '
                      'افتراضي للسيارات وآخر للدراجات، وتغييره وقت الحفظ.',
                      'Logos utilisés pour la plaque et le cage logo.'),
                  style: TextStyle(fontSize: 11, color: appMuted(c), height: 1.5),
                ),
                const SizedBox(height: 10),
                if (_error != null)
                  Text(_error!, style: TextStyle(fontSize: 11, color: appBad(c))),
                if (_logos.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      ot('لا لوغوهات بعد — أضف صورة لوغو من الزر أعلى.',
                          'Aucun logo — ajoutez-en un.'),
                      style: TextStyle(fontSize: 11.5, color: appMuted(c)),
                    ),
                  )
                else
                  for (final logo in _logos)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: appSurfaceHigh(c),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: appBorder(c)),
                      ),
                      child: Column(
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              _thumb(logo),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      logo.name,
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w900,
                                          color: appText(c)),
                                    ),
                                    if (logo.isDefaultCar || logo.isDefaultMoto)
                                      Text(
                                        <String>[
                                          if (logo.isDefaultCar) ot('افتراضي للسيارات', 'défaut voiture'),
                                          if (logo.isDefaultMoto) ot('افتراضي للدراجات', 'défaut moto'),
                                        ].join(' · '),
                                        style: TextStyle(fontSize: 9.5, color: appGold(c)),
                                      ),
                                  ],
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: ot('تعديل', 'Renommer'),
                                onPressed: () => _rename(logo),
                                icon: Icon(Icons.edit_outlined, size: 16, color: appGood(c)),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: ot('حذف', 'Supprimer'),
                                onPressed: () => _delete(logo),
                                icon: Icon(Icons.delete_outline_rounded,
                                    size: 16, color: appBad(c)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: _defaultToggle(
                                  c,
                                  label: ot('افتراضي للسيارة', 'Défaut voiture'),
                                  value: logo.isDefaultCar,
                                  onChanged: (v) async {
                                    await widget.repo
                                        .setDefaultLogo(logo.uuid, PlateVehicle.car, value: v);
                                    await _load();
                                  },
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _defaultToggle(
                                  c,
                                  label: ot('افتراضي للدراجة', 'Défaut moto'),
                                  value: logo.isDefaultMoto,
                                  onChanged: (v) async {
                                    await widget.repo.setDefaultLogo(
                                        logo.uuid, PlateVehicle.motorcycle, value: v);
                                    await _load();
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                const SizedBox(height: 8),
                PrimaryButton(
                  label: ot('إضافة لوغو جديد', 'Ajouter un logo'),
                  icon: Icons.add_photo_alternate_rounded,
                  onPressed: _addLogo,
                ),
              ],
            ),
    );
  }

  Widget _thumb(PlateLogo logo) {
    Uint8List? bytes;
    try {
      bytes = logo.dataB64.isEmpty ? null : base64Decode(logo.dataB64);
    } catch (_) {
      bytes = null;
    }
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: appSurface(context),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: appBorder(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: bytes == null
          ? Icon(Icons.workspace_premium_rounded, size: 20, color: appGold(context))
          : Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true),
    );
  }

  Widget _defaultToggle(
    BuildContext c, {
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return GestureDetector(
      onTap: () => onChanged(!value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: value ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: value ? appGold(c) : appBorder(c)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(value ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 13, color: value ? kGoldLight : appMuted(c)),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  color: value ? kGoldLight : appText(c),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
