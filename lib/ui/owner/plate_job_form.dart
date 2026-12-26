import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/goods_repository.dart';
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';
import 'plate_editor.dart';
import 'plate_ref.dart';

/// استمارة عملية ترقيم جديدة/تعديل — شاشة كاملة مقسّمة إلى أقسام:
/// نوع المركبة، الزبون، اللوحة مع معاينة كبيرة، الكاج واللوغو، التركيب،
/// المواد من المخزون، الحساب والأداءات.
class PlateJobFormScreen extends StatefulWidget {
  final PlatesRepository repo;
  final PlateJob? job;
  final PlateVehicle initialVehicle;

  const PlateJobFormScreen({
    super.key,
    required this.repo,
    this.job,
    this.initialVehicle = PlateVehicle.car,
  });

  @override
  State<PlateJobFormScreen> createState() => _PlateJobFormScreenState();
}

class _PlateJobFormScreenState extends State<PlateJobFormScreen> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _name;
  late final TextEditingController _cin;
  late final TextEditingController _phone;
  late final TextEditingController _brand;
  late final TextEditingController _model;
  late final TextEditingController _digits;
  late final TextEditingController _prefecture;
  late final TextEditingController _installPrice;
  late final TextEditingController _total;
  late final TextEditingController _paid;
  late final TextEditingController _notes;

  late PlateVehicle _vehicle;
  late PlateCage _cage;
  late PlateQuality _quality;
  late DateTime _date;
  late bool _installation;
  late bool _allowNegative;
  String _method = 'نقدي';

  String _letters = '';
  String _latin = '';

  List<PlateLogo> _logos = const <PlateLogo>[];
  String _logoUuid = '';
  List<GoodsItem> _goods = const <GoodsItem>[];

  String _plateGoods = '';
  String _cageGoods = '';
  String _logoGoods = '';
  final List<PlateMaterialDraft> _extras = <PlateMaterialDraft>[];

  bool _loading = true;
  bool _saving = false;

  PlateJob? get _job => widget.job;

  @override
  void initState() {
    super.initState();
    final j = _job;
    _name = TextEditingController(text: j?.customerName ?? '');
    _cin = TextEditingController(text: j?.cin ?? '');
    _phone = TextEditingController(text: j?.phone ?? '');
    _brand = TextEditingController(text: j?.brand ?? '');
    _model = TextEditingController(text: j?.model ?? '');
    _digits = TextEditingController(text: j?.plateDigits ?? '');
    _prefecture = TextEditingController(text: j?.platePrefecture ?? j?.prefectureText ?? '');
    _installPrice = TextEditingController(
      text: (j != null && j.installationPrice > 0) ? fmtNumber(j.installationPrice) : '',
    );
    _total = TextEditingController(text: j == null ? '' : fmtNumber(j.total));
    _paid = TextEditingController(text: j == null ? '' : fmtNumber(j.paid));
    _notes = TextEditingController(text: j?.notes ?? '');
    _vehicle = j?.vehicle ?? widget.initialVehicle;
    _cage = j?.cage ?? PlateCage.none;
    _quality = j?.quality ?? PlateQuality.frenchLayer;
    _date = DateTime.tryParse(j?.date ?? '') ?? DateTime.now();
    _installation = j?.installation ?? false;
    _allowNegative = j?.allowNegative ?? false;
    _logoUuid = j?.logoUuid ?? '';
    _letters = j?.plateLetters ?? '';
    _latin = j?.plateLatin ?? '';
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _cin.dispose();
    _phone.dispose();
    _brand.dispose();
    _model.dispose();
    _digits.dispose();
    _prefecture.dispose();
    _installPrice.dispose();
    _total.dispose();
    _paid.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final logos = await widget.repo.logos();
      final goods = await GoodsRepository(widget.repo.service, ownerUid: widget.repo.ownerUid)
          .list(limit: 300);
      final mats = _job == null
          ? const <PlateMaterial>[]
          : await widget.repo.materials(_job!.uuid);
      if (!mounted) return;
      setState(() {
        _logos = logos;
        _goods = goods;
        for (final m in mats) {
          if (m.role == PlateMaterialRole.plate) _plateGoods = m.goodsUuid;
          if (m.role == PlateMaterialRole.cage) {
            _cageGoods = m.goodsUuid;
            if (_cage == PlateCage.none) _cage = _defaultCage(_vehicle);
          }
          if (m.role == PlateMaterialRole.logo) {
            _logoGoods = m.goodsUuid;
            _cage = PlateCage.logo;
          }
          if (m.role == PlateMaterialRole.extra) {
            _extras.add(PlateMaterialDraft(goodsUuid: m.goodsUuid, qty: m.qty));
          }
        }
        if (_logoUuid.isEmpty && _cage == PlateCage.logo) {
          _logoUuid = PlatesRepository.suggestLogo(
                logos: logos,
                vehicle: _vehicle,
                brand: _brand.text,
              )?.uuid ??
              '';
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  int get _count => PlatesRepository.plateCountFor(_vehicle);

  PlateCage _defaultCage(PlateVehicle v) =>
      v == PlateVehicle.car ? PlateCage.carNormal : PlateCage.motorcycleNormal;

  PlateLogo? get _logo {
    for (final l in _logos) {
      if (l.uuid == _logoUuid) return l;
    }
    return null;
  }

  Uint8List? _bytesOf(PlateLogo? logo) {
    if (logo == null || logo.dataB64.isEmpty) return null;
    try {
      return base64Decode(logo.dataB64);
    } catch (_) {
      return null;
    }
  }

  GoodsItem? _goodsByUuid(String uuid) {
    for (final g in _goods) {
      if (g.uuid == uuid) return g;
    }
    return null;
  }

  /// الكميات المطلوبة فعلياً (تُحسب تلقائياً من المركبة والكاج).
  List<PlateMaterialDraft> _materials() => PlatesRepository.autoMaterials(
        vehicle: _vehicle,
        cage: _cage,
        plateGoods: _plateGoods,
        cageGoods: _cageGoods,
        logoGoods: _logoGoods,
        extras: _extras,
      );

  Map<String, double> _required() {
    final map = <String, double>{};
    for (final m in _materials()) {
      map[m.goodsUuid] = (map[m.goodsUuid] ?? 0) + m.qty;
    }
    return map;
  }

  List<String> _shortages() {
    final out = <String>[];
    _required().forEach((uuid, qty) {
      final item = _goodsByUuid(uuid);
      if (item == null) return;
      if (item.qty + 0.0001 < qty) {
        out.add('${item.name}: المطلوب ${fmtNumber(qty)} · المتوفر ${fmtNumber(item.qty)}');
      }
    });
    return out;
  }

  double get _materialsCost {
    var sum = 0.0;
    _required().forEach((uuid, qty) {
      final item = _goodsByUuid(uuid);
      if (item == null) return;
      sum += qty * item.purchasePrice;
    });
    return sum;
  }

  double _num(TextEditingController c) =>
      double.tryParse(c.text.replaceAll(' ', '').replaceAll(',', '.')) ?? 0;

  void _suggestTotal() {
    final mats = _materialsCost;
    final install = _installation ? _num(_installPrice) : 0.0;
    final base = mats + install;
    final withMargin = base <= 0 ? 0.0 : base * 1.3;
    final rounded = (withMargin / 10).ceil() * 10.0;
    setState(() => _total.text = fmtNumber(rounded));
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? true)) return;
    final shortages = _shortages();
    if (shortages.isNotEmpty && !_allowNegative) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('المخزون غير كافٍ'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text('لن يُحفظ أي خصم جزئي. الكميات الناقصة:'),
              const SizedBox(height: 8),
              for (final s in shortages)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• $s', style: const TextStyle(fontSize: 12)),
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('رجوع')),
          ],
        ),
      );
      return;
    }
    setState(() => _saving = true);
    final draft = PlateJobDraft(
      date: '${_date.year.toString().padLeft(4, '0')}-'
          '${_date.month.toString().padLeft(2, '0')}-'
          '${_date.day.toString().padLeft(2, '0')}',
      customerName: _name.text.trim(),
      cin: _cin.text.trim(),
      plateNo: '',
      quality: _quality,
      total: _num(_total),
      paid: _num(_paid),
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      vehicle: _vehicle,
      plateDigits: _digits.text.trim(),
      plateLetters: _letters.trim(),
      platePrefecture: _prefecture.text.trim(),
      cage: _cage,
      installation: _installation,
      plateKind: _cage == PlateCage.logo ? PlateKind.logo : PlateKind.normal,
      plateLatin: _latin.trim(),
      logoUuid: _cage == PlateCage.logo ? _logoUuid : '',
      materials: _materials(),
      allowNegative: _allowNegative,
      phone: _phone.text.trim(),
      brand: _brand.text.trim(),
      model: _model.text.trim(),
      installationPrice: _installation ? _num(_installPrice) : 0,
      plateCount: _count,
    );
    try {
      if (_job == null) {
        await widget.repo.createJob(draft);
      } else {
        await widget.repo.updateJob(_job!.uuid, draft);
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  // ------------------------------ واجهة ------------------------------

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Scaffold(
      backgroundColor: appBg(c),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            _header(c),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : Form(
                      key: _formKey,
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 20),
                        children: <Widget>[
                          _vehicleSection(c),
                          const SizedBox(height: 12),
                          _customerSection(c),
                          const SizedBox(height: 12),
                          _plateSection(c),
                          const SizedBox(height: 12),
                          _cageSection(c),
                          const SizedBox(height: 12),
                          _installSection(c),
                          const SizedBox(height: 12),
                          _materialsSection(c),
                          const SizedBox(height: 12),
                          _moneySection(c),
                          const SizedBox(height: 12),
                          _notesSection(c),
                        ],
                      ),
                    ),
            ),
            _bottomBar(c),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: appEmerald(c),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: 'رجوع',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close_rounded, color: kGoldLight),
          ),
          const SizedBox(width: 2),
          Icon(Icons.directions_car_filled_rounded, color: kGoldLight, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _job == null ? 'عملية جديدة' : OS.editOperation,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          if (_job != null)
            IconButton(
              tooltip: OS.deleteOperation,
              onPressed: _deleteJob,
              icon: const Icon(Icons.delete_outline_rounded, color: kGoldLight),
            ),
        ],
      ),
    );
  }

  Future<void> _deleteJob() async {
    final j = _job;
    if (j == null) return;
    final ok = await ownerConfirm(context, '${OS.deleteOperation}؟\n${OS.deleteConfirm}');
    if (!ok) return;
    await widget.repo.deleteJob(j.uuid);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Widget _vehicleSection(BuildContext c) {
    return _Section(
      icon: Icons.directions_car_filled_rounded,
      title: 'نوع المركبة',
      child: Row(
        children: <Widget>[
          Expanded(child: _vehicleTile(c, PlateVehicle.car, 'سيارة', 'لوحتان', Icons.directions_car_filled_rounded)),
          const SizedBox(width: 8),
          Expanded(
            child: _vehicleTile(c, PlateVehicle.motorcycle, 'دراجة نارية', 'لوحة واحدة', Icons.two_wheeler_rounded),
          ),
        ],
      ),
    );
  }

  Widget _vehicleTile(BuildContext c, PlateVehicle v, String label, String count, IconData icon) {
    final active = _vehicle == v;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() {
        _vehicle = v;
        if (_cage != PlateCage.none && _cage != PlateCage.logo) {
          _cage = _defaultCage(v);
        }
        if (_cage == PlateCage.logo) {
          _logoUuid = PlatesRepository.suggestLogo(
                logos: _logos,
                vehicle: v,
                brand: _brand.text,
              )?.uuid ??
              _logoUuid;
        }
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: active ? appGold(c) : appBorder(c), width: active ? 1.4 : 1),
        ),
        child: Column(
          children: <Widget>[
            Icon(icon, size: 24, color: active ? kGoldLight : appMuted(c)),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                color: active ? Colors.white : appText(c),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              count,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: active ? kGoldLight : appMuted(c),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _customerSection(BuildContext c) {
    return _Section(
      icon: Icons.person_rounded,
      title: 'معلومات الزبون',
      child: Column(
        children: <Widget>[
          _field(_name, 'الاسم الكامل', required: true, icon: Icons.person_outline_rounded),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(child: _field(_cin, 'رقم البطاقة الوطنية CIN', required: true, ltr: true)),
              const SizedBox(width: 8),
              Expanded(
                child: _field(_phone, 'الهاتف (اختياري)', keyboard: TextInputType.phone, ltr: true),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _pickBrand,
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: _vehicle == PlateVehicle.car ? 'ماركة السيارة' : 'ماركة الدراجة',
                      isDense: true,
                      suffixIcon: const Icon(Icons.arrow_drop_down_rounded),
                    ),
                    child: Text(
                      _brand.text.trim().isEmpty ? 'اختر أو أضف ماركة' : _brand.text.trim(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _brand.text.trim().isEmpty ? appMuted(c) : appText(c),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _field(
                  _model,
                  _vehicle == PlateVehicle.car ? 'الموديل (اختياري)' : 'طراز الدراجة (اختياري)',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _pickBrand() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BrandSheet(repo: widget.repo, vehicle: _vehicle, current: _brand.text),
    );
    if (picked == null) return;
    setState(() {
      _brand.text = picked;
      if (_cage == PlateCage.logo) {
        final suggested = PlatesRepository.suggestLogo(
          logos: _logos,
          vehicle: _vehicle,
          brand: picked,
        );
        if (suggested != null) _logoUuid = suggested.uuid;
      }
    });
  }

  Widget _plateSection(BuildContext c) {
    final logo = _logo;
    return _Section(
      icon: Icons.credit_card_rounded,
      title: 'معلومات اللوحة',
      child: Column(
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: appBorder(c)),
            ),
            child: Center(
              child: MoroccanPlateBadge(
                vehicle: _vehicle,
                digits: _digits.text,
                letters: _letters,
                latin: _latin,
                prefecture: _prefecture.text,
                cage: _cage,
                plateLogo: _cage == PlateCage.logo,
                logoB64: _cage == PlateCage.logo ? logo?.dataB64 : null,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                flex: 4,
                child: _field(
                  _digits,
                  'أرقام التسجيل',
                  required: true,
                  ltr: true,
                  keyboard: TextInputType.number,
                  formatters: <TextInputFormatter>[westernDigitsInputFormatter],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _pickLetters,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'الحروف (عربي/لاتيني)',
                      isDense: true,
                      suffixIcon: Icon(Icons.grid_view_rounded, size: 18),
                    ),
                    child: Text(
                      _letters.isEmpty ? 'اختر الحروف' : '$_letters  ·  $_latin',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: _letters.isEmpty ? appMuted(c) : appText(c),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _pickPrefecture,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'العمالة / الإقليم',
                      isDense: true,
                      suffixIcon: Icon(Icons.search_rounded, size: 18),
                    ),
                    child: Text(
                      _prefecture.text.trim().isEmpty ? 'اختر العمالة' : _prefecture.text.trim(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: _prefecture.text.trim().isEmpty ? appMuted(c) : appText(c),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InputDecorator(
                  decoration: InputDecoration(labelText: OS.quality, isDense: true),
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
                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                      ],
                      onChanged: (v) => setState(() => _quality = v ?? PlateQuality.frenchLayer),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: appGold(c).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'عدد اللوحات: $_count (${_vehicle == PlateVehicle.car ? 'سيارة' : 'دراجة'})',
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900, color: appGold(c)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickLetters() async {
    final result = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => OwnerSheet(
        title: 'اختيار الحروف (عربي / لاتيني)',
        onClose: () => Navigator.of(context).pop(),
        child: _LetterPicker(
          initial: _letters,
          onDone: (ar, lat) => Navigator.of(context).pop(<String>[ar, lat]),
        ),
      ),
    );
    if (result == null) return;
    setState(() {
      _letters = result[0];
      _latin = result[1];
    });
  }

  Future<void> _pickPrefecture() async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => OwnerSheet(
        title: 'العمالة / الإقليم',
        onClose: () => Navigator.of(context).pop(),
        child: _PrefecturePicker(
          initial: _prefecture.text,
          onPick: (v) => Navigator.of(context).pop(v),
        ),
      ),
    );
    if (result == null) return;
    setState(() => _prefecture.text = result);
  }

  Widget _cageSection(BuildContext c) {
    final logo = _logo;
    return _Section(
      icon: Icons.workspace_premium_rounded,
      title: 'الكاج واللوغو',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _cageChip(c, PlateCage.none, 'بدون كاج', Icons.do_not_disturb_alt_rounded),
              _cageChip(c, PlateCage.carNormal, 'كاج عادي', Icons.directions_car_filled_rounded),
              _cageChip(c, PlateCage.logo, 'كاج بلوغو', Icons.workspace_premium_rounded),
            ],
          ),
          if (_cage != PlateCage.none) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              'عدد الكاجات: $_count (نفس عدد اللوحات)',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: appMuted(c)),
            ),
          ],
          if (_cage != PlateCage.none) ...<Widget>[
            const SizedBox(height: 10),
            if (_logos.isEmpty)
              Text(
                'لا يوجد لوغو محفوظ. أضفه من «إدارة اللوغوهات».',
                style: TextStyle(fontSize: 11.5, color: appMuted(c)),
              )
            else
              SizedBox(
                height: 78,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _logos.length + 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    if (i == _logos.length) {
                      return _manageLogosTile(c);
                    }
                    final l = _logos[i];
                    final active = _cage == PlateCage.logo && l.uuid == _logoUuid;
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() {
                        _cage = PlateCage.logo;
                        _logoUuid = l.uuid;
                      }),
                      child: Container(
                        width: 78,
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: active ? appEmerald(c) : appSurface(c),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: active ? appGold(c) : appBorder(c)),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            _logoThumb(l, size: 32),
                            const SizedBox(height: 4),
                            Text(
                              l.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 8.8,
                                fontWeight: FontWeight.w800,
                                color: active ? Colors.white : appText(c),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (_cage == PlateCage.logo && logo != null) ...<Widget>[
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Icon(Icons.check_circle_rounded, size: 14, color: appGood(c)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'اللوغو المعاين: ${logo.name}${_brand.text.trim().isEmpty ? '' : ' (اقتراح ${_brand.text.trim()})'}',
                      maxLines: 2,
                      style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _manageLogosTile(BuildContext c) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openLogoManager,
      child: Container(
        width: 78,
        decoration: BoxDecoration(
          color: appSurface(c),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: appBorder(c)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(Icons.settings_rounded, size: 22, color: appGold(c)),
            const SizedBox(height: 4),
            Text(
              'إدارة اللوغوهات',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 8.8, fontWeight: FontWeight.w800, color: appMuted(c)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _logoThumb(PlateLogo logo, {double size = 32}) {
    final bytes = _bytesOf(logo);
    if (bytes == null) {
      return Icon(Icons.image_not_supported_rounded, size: size, color: appMuted(context));
    }
    return ClipOval(
      child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true),
    );
  }

  Future<void> _openLogoManager() async {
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
      if (_logoUuid.isEmpty) {
        _logoUuid = PlatesRepository.suggestLogo(
              logos: logos,
              vehicle: _vehicle,
              brand: _brand.text,
            )?.uuid ??
            '';
      }
    });
  }

  Widget _cageChip(BuildContext c, PlateCage cage, String label, IconData icon) {
    final active = _cage == cage;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => setState(() {
        _cage = cage;
        if (cage == PlateCage.logo && _logoUuid.isEmpty) {
          _logoUuid = PlatesRepository.suggestLogo(
                logos: _logos,
                vehicle: _vehicle,
                brand: _brand.text,
              )?.uuid ??
              '';
        }
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? appGold(c) : appBorder(c)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 15, color: active ? kGoldLight : appMuted(c)),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w900,
                color: active ? Colors.white : appText(c),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _installSection(BuildContext c) {
    return _Section(
      icon: Icons.handyman_rounded,
      title: 'خدمة التركيب',
      trailing: Switch.adaptive(
        value: _installation,
        onChanged: (v) => setState(() => _installation = v),
        activeTrackColor: appEmerald(c),
      ),
      child: _installation
          ? Column(
              children: <Widget>[
                const SizedBox(height: 4),
                _field(
                  _installPrice,
                  'ثمن خدمة التركيب (DH)',
                  ltr: true,
                  keyboard: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    'يُضاف إلى المجموع النهائي ويُحفظ في تفاصيل العملية.',
                    style: TextStyle(fontSize: 10, color: appMuted(c)),
                  ),
                ),
              ],
            )
          : Text(
              'اختيارية — غير مفعّلة لهذه العملية.',
              style: TextStyle(fontSize: 11, color: appMuted(c)),
            ),
    );
  }

  Widget _materialsSection(BuildContext c) {
    final shortages = _shortages();
    return _Section(
      icon: Icons.inventory_2_rounded,
      title: 'مواد من المخزون',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _materialTile(
            c,
            role: PlateMaterialRole.plate,
            label: 'مادة اللوحة',
            uuid: _plateGoods,
            autoQty: _count.toDouble(),
            onPick: (uuid) => setState(() => _plateGoods = uuid),
            onClear: () => setState(() => _plateGoods = ''),
          ),
          if (_cage != PlateCage.none) ...<Widget>[
            const SizedBox(height: 8),
            _materialTile(
              c,
              role: PlateMaterialRole.cage,
              label: 'مادة الكاج',
              uuid: _cageGoods,
              autoQty: _count.toDouble(),
              onPick: (uuid) => setState(() => _cageGoods = uuid),
              onClear: () => setState(() => _cageGoods = ''),
            ),
          ],
          if (_cage == PlateCage.logo) ...<Widget>[
            const SizedBox(height: 8),
            _materialTile(
              c,
              role: PlateMaterialRole.logo,
              label: 'مادة اللوغو',
              uuid: _logoGoods,
              autoQty: _count.toDouble(),
              onPick: (uuid) => setState(() => _logoGoods = uuid),
              onClear: () => setState(() => _logoGoods = ''),
            ),
          ],
          const SizedBox(height: 10),
          if (_extras.isNotEmpty)
            for (var i = 0; i < _extras.length; i++) ...<Widget>[
              _extraRow(c, i),
              const SizedBox(height: 6),
            ],
          SecondaryButton(
            label: 'إضافة مادة إضافية',
            icon: Icons.add_rounded,
            onPressed: _addExtra,
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: appBorder(c)),
            ),
            child: Row(
              children: <Widget>[
                Icon(Icons.calculate_rounded, size: 16, color: appGold(c)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'تكلفة المواد: ${ownerLtr(fmtMoney(_materialsCost))}',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c)),
                  ),
                ),
              ],
            ),
          ),
          if (shortages.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: appBad(c).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: appBad(c).withValues(alpha: 0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(Icons.error_outline_rounded, size: 16, color: appBad(c)),
                      const SizedBox(width: 6),
                      Text(
                        'مخزون غير كافٍ',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: appBad(c)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (final s in shortages)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(s, style: TextStyle(fontSize: 10.5, color: appBad(c))),
                    ),
                ],
              ),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _allowNegative,
              onChanged: (v) => setState(() => _allowNegative = v ?? false),
              title: Text(
                'السماح بمخزون سالب لهذه العملية',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: appText(c)),
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
          if (_cage == PlateCage.none)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'بدون كاج ⇒ لا تُخصم أي مادة كاج من المخزون.',
                style: TextStyle(fontSize: 10, color: appMuted(c)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _materialTile(
    BuildContext c, {
    required String role,
    required String label,
    required String uuid,
    required double autoQty,
    required ValueChanged<String> onPick,
    required VoidCallback onClear,
  }) {
    final item = _goodsByUuid(uuid);
    final enough = item != null && item.qty + 0.0001 >= autoQty;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () async {
        final picked = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (_) => _GoodsSheet(items: _goods, title: 'اختيار $label'),
        );
        if (picked != null) onPick(picked);
      },
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: appSurface(c),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: appBorder(c)),
        ),
        child: Row(
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: appGold(c).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                PlateMaterialRole.label(role),
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: appGold(c)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    item == null ? 'اختر $label من السلع' : item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: item == null ? appMuted(c) : appText(c),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item == null
                        ? 'الكمية المطلوبة: ${fmtNumber(autoQty)} (تلقائي)'
                        : 'المطلوب ${fmtNumber(autoQty)} · المتوفر ${fmtNumber(item.qty)}',
                    style: TextStyle(
                      fontSize: 9.8,
                      fontWeight: FontWeight.w700,
                      color: item == null ? appMuted(c) : (enough ? appGood(c) : appBad(c)),
                    ),
                  ),
                ],
              ),
            ),
            if (item != null)
              IconButton(
                onPressed: onClear,
                icon: Icon(Icons.close_rounded, size: 16, color: appMuted(c)),
              )
            else
              Icon(Icons.chevron_left_rounded, size: 18, color: appMuted(c)),
          ],
        ),
      ),
    );
  }

  Widget _extraRow(BuildContext c, int index) {
    final extra = _extras[index];
    final item = _goodsByUuid(extra.goodsUuid);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item?.name ?? 'مادة',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: appText(c)),
                ),
                Text(
                  'المتوفر ${fmtNumber(item?.qty ?? 0)}',
                  style: TextStyle(fontSize: 9.5, color: appMuted(c)),
                ),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() {
              final q = extra.qty - 1;
              if (q <= 0) {
                _extras.removeAt(index);
              } else {
                _extras[index] = extra.copyWith(qty: q);
              }
            }),
            icon: const Icon(Icons.remove_circle_outline_rounded, size: 18),
          ),
          Text(
            fmtNumber(extra.qty),
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: appText(c)),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() {
              _extras[index] = extra.copyWith(qty: extra.qty + 1);
            }),
            icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _extras.removeAt(index)),
            icon: Icon(Icons.delete_outline_rounded, size: 18, color: appBad(c)),
          ),
        ],
      ),
    );
  }

  Future<void> _addExtra() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _GoodsSheet(items: _goods, title: 'إضافة مادة إضافية'),
    );
    if (picked == null) return;
    setState(() {
      for (var i = 0; i < _extras.length; i++) {
        if (_extras[i].goodsUuid == picked) {
          _extras[i] = _extras[i].copyWith(qty: _extras[i].qty + 1);
          return;
        }
      }
      _extras.add(PlateMaterialDraft(goodsUuid: picked, qty: 1));
    });
  }

  Widget _moneySection(BuildContext c) {
    final install = _installation ? _num(_installPrice) : 0.0;
    final total = _num(_total);
    final paid = _num(_paid);
    final remaining = total - paid;
    return _Section(
      icon: Icons.payments_rounded,
      title: 'الحساب والأداءات',
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _field(
                  _total,
                  OS.total,
                  ltr: true,
                  keyboard: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _field(
                  _paid,
                  OS.paidAmount,
                  ltr: true,
                  keyboard: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Wrap(
                  spacing: 6,
                  children: <Widget>[
                    for (final m in <String>['نقدي', 'تحويل', 'شيك'])
                      ChoiceChip(
                        label: Text(m, style: const TextStyle(fontSize: 10.5)),
                        selected: _method == m,
                        onSelected: (_) => setState(() => _method = m),
                      ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: _suggestTotal,
                icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                label: const Text('اقتراح', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: appBorder(c)),
            ),
            child: Row(
              children: <Widget>[
                Expanded(child: _sumCell(c, 'الإجمالي', fmtMoney(total))),
                Expanded(child: _sumCell(c, 'المدفوع', fmtMoney(paid))),
                Expanded(
                  child: _sumCell(c, 'المتبقي', fmtMoney(remaining < 0 ? 0 : remaining)),
                ),
              ],
            ),
          ),
          if (install > 0 || _materialsCost > 0) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              'مواد ${ownerLtr(fmtMoney(_materialsCost))}'
              '${install > 0 ? ' · تركيب ${ownerLtr(fmtMoney(install))}' : ''}',
              style: TextStyle(fontSize: 10, color: appMuted(c)),
            ),
          ],
          const SizedBox(height: 8),
          OwnerDateField(date: _date, onChanged: (d) => setState(() => _date = d)),
        ],
      ),
    );
  }

  Widget _sumCell(BuildContext c, String label, String value) {
    return Column(
      children: <Widget>[
        Text(label, style: TextStyle(fontSize: 9, color: appMuted(c))),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
          ),
        ),
      ],
    );
  }

  Widget _notesSection(BuildContext c) {
    return _Section(
      icon: Icons.sticky_note_2_rounded,
      title: OS.notes,
      child: _field(_notes, 'ملاحظات اختيارية', maxLines: 3),
    );
  }

  Widget _bottomBar(BuildContext c) {
    final total = _num(_total);
    final paid = _num(_paid);
    final remaining = total - paid;
    final shortages = _shortages();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: appSurface(c),
        border: Border(top: BorderSide(color: appBorder(c))),
        boxShadow: appShadowList(c),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '$_count ${_vehicle == PlateVehicle.car ? 'لوحتان' : 'لوحة'} · ${_cage == PlateCage.none ? 'بدون كاج' : (_cage == PlateCage.logo ? 'كاج بلوغو' : 'كاج عادي')}',
                  style: TextStyle(fontSize: 9.5, color: appMuted(c), fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${ownerLtr(fmtMoney(total))} · متبقي ${ownerLtr(fmtMoney(remaining < 0 ? 0 : remaining))}',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: appText(c)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 178,
            height: 46,
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.save_rounded, size: 18),
              label: Text(
                shortages.isNotEmpty && !_allowNegative ? 'مراجعة المخزون' : 'حفظ العملية',
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool required = false,
    bool ltr = false,
    TextInputType? keyboard,
    List<TextInputFormatter>? formatters,
    int maxLines = 1,
    ValueChanged<String>? onChanged,
    IconData? icon,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboard,
      inputFormatters: formatters,
      maxLines: maxLines,
      textDirection: ltr ? TextDirection.ltr : null,
      onChanged: onChanged,
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null
          : null,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        prefixIcon: icon == null ? null : Icon(icon, size: 18),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;

  const _Section({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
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
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

// ═══════════════════════ اختيار الماركة (بحث + إضافة) ═══════════════════════

class _BrandSheet extends StatefulWidget {
  final PlatesRepository repo;
  final PlateVehicle vehicle;
  final String current;

  const _BrandSheet({required this.repo, required this.vehicle, required this.current});

  @override
  State<_BrandSheet> createState() => _BrandSheetState();
}

class _BrandSheetState extends State<_BrandSheet> {
  final _q = TextEditingController();
  List<String> _brands = const <String>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final brands = await widget.repo.brands(vehicle: widget.vehicle);
      if (!mounted) return;
      setState(() {
        _brands = brands;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _add(String name) async {
    try {
      final clean = await widget.repo.addBrand(name, widget.vehicle);
      if (!mounted) return;
      Navigator.of(context).pop(clean);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final q = _q.text.trim().toLowerCase();
    final list = _brands.where((b) => q.isEmpty || b.toLowerCase().contains(q)).toList();
    return OwnerSheet(
      title: widget.vehicle == PlateVehicle.car ? 'ماركة السيارة' : 'ماركة الدراجة',
      onClose: () => Navigator.of(context).pop(),
      child: Column(
        children: <Widget>[
          TextField(
            controller: _q,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'ابحث عن ماركة…',
              isDense: true,
              prefixIcon: Icon(Icons.search_rounded, size: 18),
            ),
          ),
          if (q.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () => _add(_q.text.trim()),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: Text('إضافة «${_q.text.trim()}» كماركة جديدة'),
                ),
              ),
            ),
          const SizedBox(height: 6),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(
                        'لا توجد ماركة مطابقة',
                        style: TextStyle(fontSize: 12, color: appMuted(c)),
                      ),
                    )
                  : ListView.builder(
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final name = list[i];
                        final active = name == widget.current;
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            Icons.directions_car_filled_rounded,
                            size: 18,
                            color: active ? appGold(c) : appMuted(c),
                          ),
                          title: Text(
                            name,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: active ? FontWeight.w900 : FontWeight.w700,
                              color: appText(c),
                            ),
                          ),
                          trailing: active
                              ? Icon(Icons.check_rounded, size: 18, color: appGood(c))
                              : null,
                          onTap: () => Navigator.of(context).pop(name),
                        );
                      },
                    ),
            ),
        ],
      ),
    );
  }
}

// ═══════════════════════════ اختيار الحروف ═══════════════════════════

class _LetterPicker extends StatefulWidget {
  final String initial;
  final void Function(String ar, String lat) onDone;

  const _LetterPicker({required this.initial, required this.onDone});

  @override
  State<_LetterPicker> createState() => _LetterPickerState();
}

class _LetterPickerState extends State<_LetterPicker> {
  final List<PlateLetterPair> _selected = <PlateLetterPair>[];

  @override
  void initState() {
    super.initState();
    for (final part in widget.initial.split(RegExp(r'[\s,،|]+'))) {
      final pair = platePairFor(part);
      if (pair != null && !_selected.any((p) => p.ar == pair.ar)) _selected.add(pair);
    }
  }

  void _toggle(PlateLetterPair pair) {
    setState(() {
      final idx = _selected.indexWhere((p) => p.ar == pair.ar);
      if (idx >= 0) {
        _selected.removeAt(idx);
      } else {
        if (_selected.length >= 3) _selected.removeAt(0);
        _selected.add(pair);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Column(
      children: <Widget>[
        Text(
          'اختر حتى 3 حروف — العربي مرتبط باللاتيني تلقائياً',
          style: TextStyle(fontSize: 11, color: appMuted(c)),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 5,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              childAspectRatio: 1.1,
            ),
            itemCount: kPlateLetterPairs.length,
            itemBuilder: (_, i) {
              final p = kPlateLetterPairs[i];
              final active = _selected.any((e) => e.ar == p.ar);
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _toggle(p),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: active ? appEmerald(c) : appSurface(c),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: active ? appGold(c) : appBorder(c)),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Text(
                        p.ar,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: active ? Colors.white : appText(c),
                        ),
                      ),
                      Text(
                        p.lat,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          color: active ? kGoldLight : appMuted(c),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _selected.isEmpty
                    ? 'لم تختر حرفاً بعد'
                    : '${_selected.map((e) => e.ar).join(' ')}  ·  ${_selected.map((e) => e.lat).join(' ')}',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: appText(c)),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => widget.onDone(
                _selected.map((e) => e.ar).join(' '),
                _selected.map((e) => e.lat).join(' '),
              ),
              icon: const Icon(Icons.check_rounded, size: 16),
              label: const Text('تأكيد', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ],
    );
  }
}

// ═══════════════════════════ اختيار العمالة ═══════════════════════════

class _PrefecturePicker extends StatefulWidget {
  final String initial;
  final ValueChanged<String> onPick;

  const _PrefecturePicker({required this.initial, required this.onPick});

  @override
  State<_PrefecturePicker> createState() => _PrefecturePickerState();
}

class _PrefecturePickerState extends State<_PrefecturePicker> {
  final _q = TextEditingController();
  late String _value = widget.initial;

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final q = _q.text.trim();
    final list = kPlatePrefectures.where((p) => q.isEmpty || p.contains(q)).toList();
    return Column(
      children: <Widget>[
        TextField(
          controller: _q,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            hintText: 'ابحث عن عمالة أو رمز…',
            isDense: true,
            prefixIcon: Icon(Icons.search_rounded, size: 18),
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: ListView.builder(
            itemCount: list.length,
            itemBuilder: (_, i) {
              final p = list[i];
              final active = p == _value;
              return ListTile(
                dense: true,
                title: Text(
                  p,
                  textDirection: RegExp(r'^\d+$').hasMatch(p) ? TextDirection.ltr : null,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w900 : FontWeight.w700,
                    color: appText(c),
                  ),
                ),
                trailing: active ? Icon(Icons.check_rounded, size: 18, color: appGood(c)) : null,
                onTap: () {
                  setState(() => _value = p);
                  widget.onPick(p);
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════ اختيار مادة من المخزون ═══════════════════════════

class _GoodsSheet extends StatefulWidget {
  final List<GoodsItem> items;
  final String title;

  const _GoodsSheet({required this.items, required this.title});

  @override
  State<_GoodsSheet> createState() => _GoodsSheetState();
}

class _GoodsSheetState extends State<_GoodsSheet> {
  final _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    final q = _q.text.trim().toLowerCase();
    final list = widget.items
        .where((g) => q.isEmpty || g.name.toLowerCase().contains(q))
        .toList();
    return OwnerSheet(
      title: widget.title,
      onClose: () => Navigator.of(context).pop(),
      child: Column(
        children: <Widget>[
          TextField(
            controller: _q,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'ابحث في السلع…',
              isDense: true,
              prefixIcon: Icon(Icons.search_rounded, size: 18),
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text('لا توجد سلع — أضفها من صفحة السلع',
                        style: TextStyle(fontSize: 12, color: appMuted(c))),
                  )
                : ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final g = list[i];
                      return ListTile(
                        dense: true,
                        title: Text(
                          g.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w800, color: appText(c)),
                        ),
                        subtitle: Text(
                          'المتوفر ${fmtNumber(g.qty)} · ${ownerLtr(fmtMoney(g.purchasePrice))}',
                          style: TextStyle(fontSize: 10, color: appMuted(c)),
                        ),
                        trailing: Icon(
                          Icons.add_circle_outline_rounded,
                          size: 18,
                          color: g.qty > 0 ? appGold(c) : appMuted(c),
                        ),
                        onTap: () => Navigator.of(context).pop(g.uuid),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
