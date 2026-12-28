import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/demo_session.dart';
import '../../data/goods_repository.dart';
import '../../data/plate_ledger_link.dart';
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

  /// كاج ابتدائي اختياري (يُستعمل في العروض/اللقطات فقط؛ الافتراضي بلا كاج).
  final PlateCage? initialCage;

  const PlateJobFormScreen({
    super.key,
    required this.repo,
    this.job,
    this.initialVehicle = PlateVehicle.car,
    this.initialCage,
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
  String _method = 'نقدي';

  /// أنواع اللوحات من نفس مخزون السلع (مدمجة + ما أضافه المستخدم).
  List<PlateTypeOption> _plateTypes = const <PlateTypeOption>[];
  String _plateTypeKey = '';

  String _letters = '';
  String _latin = '';

  /// منتجات الأقسام الثلاثة من صفحة السلع (نفس المخزون، نفس المعرّفات).
  List<PlateStock> _plateOptions = const <PlateStock>[];
  List<PlateStock> _cageOptions = const <PlateStock>[];
  List<PlateStock> _logoOptions = const <PlateStock>[];
  List<PlateStock> _extraOptions = const <PlateStock>[];

  /// الاختيارات الفعلية **بمعرّف المنتج** — لا ربط بالاسم ولا بالدور.
  String _plateUuid = '';
  String _cageUuid = '';
  String _logoUuid = '';
  final Set<String> _extraUuids = <String>{};

  /// المواد التي ستُستهلك فعلاً (المختارة فقط) مع الكميات المطلوبة.
  List<PlateStock> _resolved = const <PlateStock>[];
  bool _materialsLoading = true;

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
    _cage = j?.cage ?? widget.initialCage ?? PlateCage.none;
    _quality = j?.quality ?? PlateQuality.frenchLayer;
    _date = DateTime.tryParse(j?.date ?? '') ?? DateTime.now();
    _installation = j?.installation ?? false;
    _plateTypeKey = j?.plateType ?? '';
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
      final plates = await widget.repo.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      final cages = await widget.repo.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[
          GoodsPlateRole.cageCar,
          GoodsPlateRole.cageMoto,
          GoodsPlateRole.cageLogo,
        ],
      );
      final logos = await widget.repo.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.logo],
      );
      final extras = await widget.repo.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.extra],
      );
      final types = await widget.repo.plateTypes();

      // استرجاع الاختيارات من مواد العملية نفسها (UUID) عند التعديل.
      final j = _job;
      if (j != null) {
        final mats = await widget.repo.materials(j.uuid);
        for (final m in mats) {
          switch (m.role) {
            case PlateMaterialRole.plate:
              _plateUuid = m.goodsUuid;
            case PlateMaterialRole.cage:
              _cageUuid = m.goodsUuid;
            case PlateMaterialRole.logo:
              _logoUuid = m.goodsUuid;
            case PlateMaterialRole.extra:
              _extraUuids.add(m.goodsUuid);
          }
        }
      }

      // استنتاج مفتاح النوع من الاسم المحفوظ في العملية (عند التعديل).
      if (_plateTypeKey.isEmpty && (j?.plateType ?? '').isNotEmpty) {
        for (final t in types) {
          if (t.name == j!.plateType) {
            _plateTypeKey = t.key;
            break;
          }
        }
      }

      // اختيار افتراضي معقول (أول منتج) بدل «لا شيء»، دون أي خصم لغير المختار.
      if (_plateUuid.isEmpty && plates.isNotEmpty) {
        PlateStock? byType;
        if (_plateTypeKey.isNotEmpty) {
          for (final p in plates) {
            if (p.plateQuality == _plateTypeKey) {
              byType = p;
              break;
            }
          }
        }
        _plateUuid =
            byType?.goodsUuid ?? _matchQuality(plates, _quality)?.goodsUuid ?? plates.first.goodsUuid;
      }
      if (_cage != PlateCage.none && _cageUuid.isEmpty) {
        _cageUuid = _cageCandidates(cages).isEmpty ? '' : _cageCandidates(cages).first.goodsUuid;
      }
      if (_cage == PlateCage.logo && _logoUuid.isEmpty) {
        _logoUuid =
            PlatesRepository.suggestGoodsLogo(options: logos, brand: _brand.text)?.goodsUuid ??
                (logos.isEmpty ? '' : logos.first.goodsUuid);
      }

      if (!mounted) return;
      setState(() {
        _plateOptions = plates;
        _cageOptions = cages;
        _logoOptions = logos;
        _extraOptions = extras;
        _plateTypes = types;
        _loading = false;
      });
      _applyPlateQuality();
      _refreshMaterials();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _materialsLoading = false;
      });
    }
  }

  PlateStock? _find(List<PlateStock> list, String uuid) {
    for (final o in list) {
      if (o.goodsUuid == uuid) return o;
    }
    return null;
  }

  PlateStock? _matchQuality(List<PlateStock> plates, PlateQuality q) {
    for (final p in plates) {
      if (p.plateQuality == q.name) return p;
    }
    return null;
  }

  /// الكاجات المناسبة لنوع المركبة: كاج السيارة للسيارة، الدراجة للدراجة،
  /// وكاج بلوغو لكلتيهما.
  List<PlateStock> _cageCandidates(List<PlateStock> cages) => <PlateStock>[
        for (final c in cages)
          if (c.role == GoodsPlateRole.cageLogo ||
              (_vehicle == PlateVehicle.car && c.role == GoodsPlateRole.cageCar) ||
              (_vehicle == PlateVehicle.motorcycle && c.role == GoodsPlateRole.cageMoto))
            c,
      ];

  /// نوع اللوحة المحفوظ في العملية يتبع المنتج المختار (UUID) لا الاسم.
  void _applyPlateQuality() {
    final p = _find(_plateOptions, _plateUuid);
    if (p != null && p.plateQuality.isNotEmpty) {
      _plateTypeKey = p.plateQuality;
      for (final q in PlateQuality.values) {
        if (q.name == p.plateQuality) {
          _quality = q;
          break;
        }
      }
    }
    if (_installation) _applyInstallSuggestion();
  }

  /// ثمن التركيب المقترح من المنتج المختار — يُستعمل فقط إن كان الحقل فارغاً.
  void _applyInstallSuggestion() {
    final p = _find(_plateOptions, _plateUuid);
    if (p == null || p.installPrice <= 0) return;
    if (_installPrice.text.trim().isEmpty) {
      _installPrice.text = fmtNumber(p.installPrice);
    }
  }

  String get _plateTypeName {
    for (final t in _plateTypes) {
      if (t.key == _plateTypeKey) return t.name;
    }
    final p = _find(_plateOptions, _plateUuid);
    if (p != null && p.plateQuality.isNotEmpty) {
      for (final t in _plateTypes) {
        if (t.key == p.plateQuality) return t.name;
      }
    }
    return _plateTypes.isEmpty ? '' : _plateTypes.first.name;
  }

  /// اختيار نوع اللوحة ديناميكياً: يحدّد المنتج المطابق بنفس نوعه (وليس بالاسم).
  void _pickPlateType(String key) {
    setState(() {
      _plateTypeKey = key;
      for (final p in _plateOptions) {
        if (p.plateQuality == key) {
          _plateUuid = p.goodsUuid;
          break;
        }
      }
    });
    _refreshMaterials();
  }

  String _typeLabel(String key) {
    for (final t in _plateTypes) {
      if (t.key == key) return t.name;
    }
    final legacy = PlateQuality.parse(key);
    return legacy == null ? key : qualityLabelAr(legacy);
  }

  PlateCage _cageOf(PlateStock? cage) {
    if (cage == null) return PlateCage.none;
    return switch (cage.role) {
      GoodsPlateRole.cageCar => PlateCage.carNormal,
      GoodsPlateRole.cageMoto => PlateCage.motorcycleNormal,
      GoodsPlateRole.cageLogo => PlateCage.logo,
      _ => PlateCage.carNormal,
    };
  }

  /// حساب المواد المختارة فقط: لوحة واحدة + كاج واحد + شعار واحد + التثبيت.
  Future<void> _refreshMaterials() async {
    if (!mounted) return;
    setState(() => _materialsLoading = true);
    final count = _count.toDouble();
    final out = <PlateStock>[];
    final plate = _find(_plateOptions, _plateUuid);
    if (plate != null) out.add(plate.withRequired(count));
    if (_cage != PlateCage.none) {
      final cage = _find(_cageOptions, _cageUuid);
      if (cage != null) out.add(cage.withRequired(count));
      if (_cage == PlateCage.logo) {
        final logo = _find(_logoOptions, _logoUuid);
        if (logo != null) out.add(logo.withRequired(count));
      }
    }
    for (final e in _extraOptions) {
      if (_extraUuids.contains(e.goodsUuid)) out.add(e.withRequired(1));
    }
    if (!mounted) return;
    setState(() {
      _resolved = out;
      _materialsLoading = false;
    });
  }

  int get _count => PlatesRepository.plateCountFor(_vehicle);

  PlateCage _defaultCage(PlateVehicle v) =>
      v == PlateVehicle.car ? PlateCage.carNormal : PlateCage.motorcycleNormal;

  PlateStock? get _logo {
    for (final l in _logoOptions) {
      if (l.goodsUuid == _logoUuid) return l;
    }
    return null;
  }

  Uint8List? _bytesOf(PlateStock? logo) {
    if (logo == null || logo.imageB64.isEmpty) return null;
    try {
      return base64Decode(logo.imageB64);
    } catch (_) {
      return null;
    }
  }

  List<PlateMaterialDraft> _materials() =>
      _resolved.map((r) => r.draft).toList(growable: false);

  /// المشاكل قبل الحفظ: مادة محذوفة/غير موجودة أو كمية غير كافية.
  List<String> _shortages() {
    final out = <String>[];
    if (_plateOptions.isEmpty) {
      out.add('لا يوجد منتج «لوحة» في قسم الترقيم بصفحة السلع — أضف نوع اللوحة أولاً.');
    } else if (_find(_plateOptions, _plateUuid) == null) {
      out.add('اختر نوع اللوحة المراد استعماله.');
    }
    if (_cage != PlateCage.none && _find(_cageOptions, _cageUuid) == null) {
      out.add('اختر نوع الكاج المراد استعماله.');
    }
    if (_cage == PlateCage.logo && _find(_logoOptions, _logoUuid) == null) {
      out.add('اختر شعار الماركة من منتجات السلع.');
    }
    for (final r in _resolved) {
      if (r.required > 0 && r.insufficient) {
        out.add('${r.name}: المطلوب ${fmtNumber(r.required)} · '
            'المتوفر ${fmtNumber(r.qty)}');
      }
    }
    return out;
  }

  double get _materialsCost {
    var sum = 0.0;
    for (final r in _resolved) {
      sum += r.lineCost;
    }
    return sum;
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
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
    if (_brand.text.trim().isEmpty) {
      _toast('اختر ماركة المركبة (أو أضف ماركة جديدة)');
      return;
    }
    if (!isValidPlateDigits(_digits.text)) {
      _toast('أرقام التسجيل من 0 إلى 99999 (5 أرقام كحد أقصى)');
      return;
    }
    if (_find(_plateOptions, _plateUuid) == null) {
      _toast('اختر نوع اللوحة من منتجات قسم «الترقيم»');
      return;
    }
    if (_cage != PlateCage.none && _find(_cageOptions, _cageUuid) == null) {
      _toast('اختر نوع الكاج من منتجات قسم «الكاج»');
      return;
    }
    if (_cage == PlateCage.logo && _find(_logoOptions, _logoUuid) == null) {
      _toast('اختر شعار الماركة من منتجات السلع');
      return;
    }
    if (_letters.trim().isEmpty || _latin.trim().isEmpty) {
      _toast('اختر حروف الترقيم (عربي/لاتيني)');
      return;
    }
    if (_prefecture.text.trim().isEmpty) {
      _toast('اختر العمالة أو الإقليم');
      return;
    }
    final shortages = _shortages();
    if (shortages.isNotEmpty) {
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
      allowNegative: false,
      phone: _phone.text.trim(),
      brand: _brand.text.trim(),
      model: _model.text.trim(),
      installationPrice: _installation ? _num(_installPrice) : 0,
      plateCount: _count,
      plateType: _plateTypeName,
      paymentMethod: _method,
    );
    try {
      final String jobUuid;
      if (_job == null) {
        jobUuid = await widget.repo.createJob(draft);
      } else {
        await widget.repo.updateJob(_job!.uuid, draft);
        jobUuid = _job!.uuid;
      }
      // وضع التجربة فقط: المقبوض يدخل المحل (نقدي) أو البنك (تحويل) بلا تكرار.
      if (DemoSession.instance.active.value) {
        final saved = await widget.repo.get(jobUuid);
        if (saved != null) {
          await PlateLedgerLink.sync(
            service: widget.repo.service,
            job: saved,
            method: _method,
          );
        }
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
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 90),
                        children: <Widget>[
                          _vehicleSection(c),
                          const SizedBox(height: 12),
                          _customerSection(c),
                          const SizedBox(height: 12),
                          _plateSection(c),
                          const SizedBox(height: 12),
                          _selectionSection(c),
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
      onTap: () {
        setState(() {
          _vehicle = v;
          if (_cage != PlateCage.none && _cage != PlateCage.logo) {
            _cage = _defaultCage(v);
          }
          // الكاج المختار يجب أن يبقى مناسباً لنوع المركبة الجديد.
          final candidates = _cageCandidates(_cageOptions);
          if (_find(candidates, _cageUuid) == null) {
            _cageUuid = candidates.isEmpty ? '' : candidates.first.goodsUuid;
          }
          if (_cage == PlateCage.logo) {
            _logoUuid = PlatesRepository.suggestGoodsLogo(
                      options: _logoOptions,
                      brand: _brand.text,
                    )?.goodsUuid ??
                _logoUuid;
          }
        });
        _refreshMaterials();
      },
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
              Expanded(child: _field(_cin, 'رقم CIN', required: true, ltr: true)),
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
                  key: const Key('plate_brand'),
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
        final suggested = PlatesRepository.suggestGoodsLogo(
          options: _logoOptions,
          brand: picked,
        );
        if (suggested != null) _logoUuid = suggested.goodsUuid;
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
                logoB64: _cage == PlateCage.logo ? logo?.imageB64 : null,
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
                  'أرقام اللوحة',
                  key: const Key('plate_digits'),
                  required: true,
                  ltr: true,
                  keyboard: TextInputType.number,
                  formatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(5),
                  ],
                  helper: 'من 0 إلى 99999 — حتى 5 أرقام (الأصفار في البداية مسموحة)',
                  validator: (v) => isValidPlateDigits(v ?? '')
                      ? null
                      : 'أدخل رقماً من 0 إلى 99999 (5 أرقام كحد أقصى)',
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: InkWell(
                  key: const Key('plate_letters'),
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
                child: _field(
                  _prefecture,
                  'العمالة / الإقليم',
                  key: const Key('plate_prefecture'),
                  required: true,
                  ltr: true,
                  keyboard: TextInputType.number,
                  formatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(2),
                  ],
                  helper: 'رقم العمالة (1 أو 2 رقم)',
                  suffixIcon: IconButton(
                    tooltip: 'قائمة العمالات',
                    onPressed: _pickPrefecture,
                    icon: const Icon(Icons.search_rounded, size: 18),
                  ),
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.isEmpty) return 'رقم العمالة مطلوب';
                    if (t.length > 2) return 'رقمان كحد أقصى';
                    return null;
                  },
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InputDecorator(
                  decoration: InputDecoration(labelText: OS.quality, isDense: true),
                  child: Text(
                    _plateTypeName.isEmpty ? 'يُحدَّد من نوع اللوحة' : _plateTypeName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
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
      builder: (_) => _SheetFrame(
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
      builder: (_) => _SheetFrame(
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

  Widget _selectionSection(BuildContext c) {
    final plates = _plateOptions;
    final cages = _cageCandidates(_cageOptions);
    final logo = _logo;
    return _Section(
      icon: Icons.tune_rounded,
      title: 'المنتجات المستعملة (من السلع)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'كل الاختيارات مرتبطة بمنتجات قسم «الترقيم» و«الكاج» في صفحة السلع '
            'بمعرّف المنتج نفسه (UUID). يُخصم فقط ما تختاره هنا.',
            style: TextStyle(fontSize: 10.5, color: appMuted(c), height: 1.5),
          ),
          const SizedBox(height: 10),
          Text('نوع اللوحة',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c))),
          const SizedBox(height: 6),
          if (_plateTypes.isNotEmpty)
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _plateTypes.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final t = _plateTypes[i];
                  final active = t.key == _plateTypeKey;
                  return ChoiceChip(
                    label: Text(t.name, style: const TextStyle(fontSize: 10)),
                    selected: active,
                    onSelected: (_) => _pickPlateType(t.key),
                  );
                },
              ),
            ),
          const SizedBox(height: 8),
          if (plates.isEmpty)
            _emptyPick(
              c,
              'لا توجد منتجات في قسم «الترقيم».\n'
              'افتح صفحة السلع ← تبويب «الترقيم» ← أضف منتجاً (أو عدّل منتجاً قائماً) '
              'واختر القسم = الترقيم. إن كانت منتجاتك القديمة في «السلع» فاستعمل '
              '«إعدادات السلع ← تصحيح تصنيف المنتجات».',
            )
          else
            SizedBox(
              height: 118,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: plates.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final p = plates[i];
                  return _pickCard(
                    c,
                    stock: p,
                    active: p.goodsUuid == _plateUuid,
                    badge: p.plateQuality.isEmpty
                        ? null
                        : _typeLabel(p.plateQuality),
                    onTap: () {
                      setState(() {
                        _plateUuid = p.goodsUuid;
                        _applyPlateQuality();
                      });
                      _refreshMaterials();
                    },
                  );
                },
              ),
            ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Text('الكاج', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c))),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () {
                  setState(() {
                    _cage = PlateCage.none;
                    _cageUuid = '';
                  });
                  _refreshMaterials();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: _cage == PlateCage.none ? appEmerald(c) : appSurfaceHigh(c),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: _cage == PlateCage.none ? appGold(c) : appBorder(c)),
                  ),
                  child: Text(
                    'بدون كاج',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      color: _cage == PlateCage.none ? Colors.white : appMuted(c),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (cages.isEmpty)
            _emptyPick(
              c,
              'لا توجد منتجات في قسم «الكاج».\n'
              'صفحة السلع ← تبويب «الكاج» ← أضف/عدّل منتجاً واختر القسم = الكاج '
              'ونوع الاستعمال (كاج سيارة / دراجة / بلوغو / شعار ماركة).',
            )
          else
            SizedBox(
              height: 118,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: cages.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final cage = cages[i];
                  final active = _cage != PlateCage.none && cage.goodsUuid == _cageUuid;
                  return _pickCard(
                    c,
                    stock: cage,
                    active: active,
                    badge: cage.role == GoodsPlateRole.cageLogo
                        ? 'كاج بلوغو'
                        : (cage.role == GoodsPlateRole.cageMoto ? 'دراجة' : 'سيارة'),
                    onTap: () {
                      setState(() {
                        _cageUuid = cage.goodsUuid;
                        _cage = _cageOf(cage);
                      });
                      _refreshMaterials();
                    },
                  );
                },
              ),
            ),
          const SizedBox(height: 14),
          Text('شعار الماركة (مع كاج بلوغو)',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c))),
          const SizedBox(height: 6),
          if (_logoOptions.isEmpty)
            _emptyPick(
              c,
              'لا توجد شعارات في قسم «الكاج». أضف منتجاً في قسم الكاج بنوع الاستعمال '
              '«شعار ماركة» ليظهر هنا.',
            )
          else
            SizedBox(
              height: 86,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _logoOptions.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final l = _logoOptions[i];
                  final active = _cage == PlateCage.logo && l.goodsUuid == _logoUuid;
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      setState(() {
                        _cage = PlateCage.logo;
                        _logoUuid = l.goodsUuid;
                        final logoCages = _cageCandidates(_cageOptions)
                            .where((x) => x.role == GoodsPlateRole.cageLogo)
                            .toList();
                        _cageUuid =
                            logoCages.isEmpty ? _cageUuid : logoCages.first.goodsUuid;
                      });
                      _refreshMaterials();
                    },
                    child: Container(
                      width: 82,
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
                          Text(
                            'متوفر ${fmtNumber(l.qty)}',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 7.6,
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
          if (_cage == PlateCage.logo && logo != null) ...<Widget>[
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Icon(Icons.check_circle_rounded, size: 14, color: appGood(c)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'المعاينة: ${logo.name}${_brand.text.trim().isEmpty ? '' : ' (اقتراح ${_brand.text.trim()})'}',
                    maxLines: 2,
                    style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                  ),
                ),
              ],
            ),
          ],
          if (_extraOptions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            Text('مواد التثبيت (اختياري)',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c))),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final e in _extraOptions)
                  FilterChip(
                    key: Key('extra_${e.goodsUuid}'),
                    selected: _extraUuids.contains(e.goodsUuid),
                    label: Text(
                      '${e.name} · متوفر ${fmtNumber(e.qty)}',
                      style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800),
                    ),
                    onSelected: (v) {
                      setState(() {
                        if (v) {
                          _extraUuids.add(e.goodsUuid);
                        } else {
                          _extraUuids.remove(e.goodsUuid);
                        }
                      });
                      _refreshMaterials();
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _emptyPick(BuildContext c, String message) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: appGold(c).withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: appGoldHairline(c)),
      ),
      child: Text(message,
          style: TextStyle(fontSize: 10.5, color: appText(c), height: 1.5)),
    );
  }

  Widget _pickCard(
    BuildContext c, {
    required PlateStock stock,
    required bool active,
    required VoidCallback onTap,
    String? badge,
  }) {
    Uint8List? bytes;
    if (stock.imageB64.isNotEmpty) {
      try {
        bytes = base64Decode(stock.imageB64);
      } catch (_) {
        bytes = null;
      }
    }
    final out = stock.qty <= 0;
    return InkWell(
      key: Key('pick_${stock.goodsUuid}'),
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: 118,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? appGold(c) : appBorder(c)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 26,
                  height: 26,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: appSurfaceHigh(c),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: bytes == null
                      ? Icon(Icons.inventory_2_rounded, size: 14, color: appMuted(c))
                      : Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true),
                ),
                const Spacer(),
                if (active)
                  const Icon(Icons.check_circle_rounded, size: 14, color: kGoldLight)
                else if (out)
                  Icon(Icons.error_rounded, size: 14, color: appBad(c)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              stock.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9.2,
                fontWeight: FontWeight.w900,
                height: 1.2,
                color: active ? Colors.white : appText(c),
              ),
            ),
            if (badge != null)
              Text(
                badge,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 7.6,
                  fontWeight: FontWeight.w700,
                  color: active ? kGoldLight : appMuted(c),
                ),
              ),
            const Spacer(),
            Text(
              'ثمن الشراء ${fmtMoney(stock.purchasePrice)} · متوفر ${fmtNumber(stock.qty)}',
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontSize: 8.4,
                fontWeight: FontWeight.w800,
                color: active ? Colors.white : appMuted(c),
              ),
            ),
            Text(
              'متوفر ${fmtNumber(stock.qty)}',
              style: TextStyle(
                fontSize: 8.2,
                fontWeight: FontWeight.w900,
                color: active ? kGoldLight : (out ? appBad(c) : appGood(c)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _logoThumb(PlateStock logo, {double size = 32}) {
    final bytes = _bytesOf(logo);
    if (bytes == null) {
      return Icon(Icons.image_not_supported_rounded, size: size, color: appMuted(context));
    }
    return ClipOval(
      child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true),
    );
  }

  Widget _installSection(BuildContext c) {
    return _Section(
      icon: Icons.handyman_rounded,
      title: 'خدمة التركيب',
      trailing: Switch.adaptive(
        value: _installation,
        onChanged: (v) => setState(() {
          _installation = v;
          if (v) _applyInstallSuggestion();
        }),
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
      title: 'المواد التي ستُستهلك من المخزون',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'تُدار المواد وأنواعها من صفحة «السلع» فقط: مادة لوحة، كاج سيارة، كاج دراجة، '
            'لوغو، أو مادة إضافية. لا تُدخل هنا أي مادة جديدة.',
            style: TextStyle(fontSize: 10.5, color: appMuted(c), height: 1.5),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Icon(Icons.science_rounded, size: 13, color: appGold(c)),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  DemoSession.instance.active.value
                      ? 'وضع التجربة: هذه الكميات للعرض فقط ولن تُخصم من مخزونك الحقيقي.'
                      : 'تُخصم هذه الكميات من مخزون السلع عند حفظ العملية (مرة واحدة فقط).',
                  style: TextStyle(fontSize: 10, color: appMuted(c), height: 1.4),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_materialsLoading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: <Widget>[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text('جارٍ حساب المواد…',
                      style: TextStyle(fontSize: 10.5, color: appMuted(c))),
                ],
              ),
            )
          else if (_resolved.isEmpty)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: appSurfaceHigh(c),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: appBorder(c)),
              ),
              child: Text(
                'لا توجد سلع مخصّصة للترقيم بعد. افتح «السلع» واختر لكل سلعة '
                'نوع استعمالها (مادة لوحة / كاج / لوغو / إضافية).',
                style: TextStyle(fontSize: 10.5, color: appMuted(c), height: 1.5),
              ),
            )
          else ...<Widget>[
            for (final r in _resolved) _resolvedRow(c, r),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Icon(Icons.calculate_rounded, size: 16, color: appGold(c)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${_count == 2 ? 'لوحتان' : 'لوحة واحدة'}'
                    '${_cage == PlateCage.none ? ' · بدون كاج' : ' · ${_cage == PlateCage.logo ? 'كاج بلوغو' : 'كاج عادي'}'}'
                    ' · تكلفة المواد ${ownerLtr(fmtMoney(_materialsCost))}',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: appText(c),
                    ),
                  ),
                ),
              ],
            ),
          ],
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
                        'المخزون غير كافٍ — لن يُحفظ',
                        style: TextStyle(
                            fontSize: 11.5, fontWeight: FontWeight.w900, color: appBad(c)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (final item in shortages)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(item, style: TextStyle(fontSize: 10.5, color: appBad(c))),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _resolvedRow(BuildContext c, PlateStock r) {
    final enough = !r.insufficient;
    Uint8List? bytes;
    if (r.imageB64.isNotEmpty) {
      try {
        bytes = base64Decode(r.imageB64);
      } catch (_) {
        bytes = null;
      }
    }
    return Container(
      key: Key('mat_${r.goodsUuid}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: enough ? appBorder(c) : appBad(c).withValues(alpha: 0.5)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: appDivider(c)),
            ),
            child: bytes == null
                ? Icon(Icons.inventory_2_rounded, size: 18, color: appMuted(c))
                : Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        r.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                          color: appText(c),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: appGold(c).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        PlateMaterialRole.label(r.draft.role),
                        style: TextStyle(
                            fontSize: 8.4, fontWeight: FontWeight.w900, color: appGold(c)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${r.category} · ${fmtMoney(r.purchasePrice)} · '
                  'المطلوب ${fmtNumber(r.required)} · المتوفر ${fmtNumber(r.qty)} · '
                  'الباقي بعد العملية ${fmtNumber(r.after)}',
                  maxLines: 2,
                  style: TextStyle(fontSize: 9.4, color: appMuted(c), height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            enough ? Icons.check_circle_rounded : Icons.error_rounded,
            size: 18,
            color: enough ? appGood(c) : appBad(c),
          ),
        ],
      ),
    );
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
                  '${_count == 2 ? 'لوحتان' : 'لوحة واحدة'} · ${_cage == PlateCage.none ? 'بدون كاج' : (_cage == PlateCage.logo ? 'كاج بلوغو' : 'كاج عادي')}',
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
                shortages.isNotEmpty ? 'المخزون غير كافٍ' : 'حفظ العملية',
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
    String? Function(String?)? validator,
    Key? key,
    String? helper,
    Widget? suffixIcon,
  }) {
    return TextFormField(
      key: key,
      controller: controller,
      keyboardType: keyboard,
      inputFormatters: formatters,
      maxLines: maxLines,
      textDirection: ltr ? TextDirection.ltr : null,
      onChanged: onChanged,
      validator: validator ??
          (required
              ? (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null
              : null),
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        helperText: helper,
        helperMaxLines: 1,
        prefixIcon: icon == null ? null : Icon(icon, size: 18),
        suffixIcon: suffixIcon,
      ),
    );
  }
}

/// إطار ورقة سفلية بارتفاع محدّد — يسمح بـ Expanded/ListView داخلها بلا أخطاء.
class _SheetFrame extends StatelessWidget {
  final String title;
  final Widget child;
  final VoidCallback? onClose;

  const _SheetFrame({required this.title, required this.child, this.onClose});

  @override
  Widget build(BuildContext context) {
    final c = context;
    final height = MediaQuery.of(c).size.height * 0.86;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: appGoldHairline(c), width: 1.2)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: <Widget>[
            const SizedBox(height: 10),
            Container(
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                color: appBorder(c),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 6, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w900, color: appText(c)),
                    ),
                  ),
                  IconButton(
                    onPressed: onClose ?? () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, size: 20, color: appMuted(c)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Material(
                type: MaterialType.transparency,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: child,
                ),
              ),
            ),
          ],
        ),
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

  /// تطبيع البحث: تجاهل حالة الأحرف والعلامات (Citroën / citroen / ستروين).
  static String _norm(String v) => v
      .toLowerCase()
      .replaceAll('ë', 'e')
      .replaceAll('é', 'e')
      .replaceAll('è', 'e')
      .replaceAll('ï', 'i')
      .replaceAll('ü', 'u')
      .replaceAll('ö', 'o')
      .replaceAll('ç', 'c')
      .replaceAll('à', 'a')
      .trim();

  @override
  Widget build(BuildContext context) {
    final c = context;
    final typed = _q.text.trim();
    final q = _norm(typed);
    final list = _brands
        .where((b) => q.isEmpty || _norm(b).contains(q))
        .toList(growable: false);
    final canAdd = typed.isNotEmpty &&
        !_brands.any((b) => _norm(b) == q);
    return _SheetFrame(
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
          if (typed.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('brand_use_typed'),
                    onPressed: () => Navigator.of(context).pop(typed),
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      'استخدام «$typed»',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
                    ),
                  ),
                  if (canAdd)
                    TextButton.icon(
                      key: const Key('brand_add_new'),
                      onPressed: () => _add(typed),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(
                        'إضافة «$typed» إلى الماركات',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                ],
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
                        'لا توجد ماركة مطابقة — استخدم النص المكتوب أعلاه',
                        style: TextStyle(fontSize: 12, color: appMuted(c)),
                      ),
                    )
                  : ListView.builder(
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final name = list[i];
                        final active = name == widget.current;
                        return ListTile(
                          key: Key('brand_$name'),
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
                key: Key('letter_${p.lat}'),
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
            SizedBox(
              width: 104,
              child: OutlinedButton.icon(
                onPressed: () => widget.onDone(
                  _selected.map((e) => e.ar).join(' '),
                  _selected.map((e) => e.lat).join(' '),
                ),
                icon: const Icon(Icons.check_rounded, size: 16),
                label: const Text('تأكيد', style: TextStyle(fontSize: 12)),
              ),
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
                key: Key('pref_$p'),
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

/// مادة محسوبة تلقائياً من سلع المخزون + بياناتها الحالية.
