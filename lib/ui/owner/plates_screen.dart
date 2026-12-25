import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';
import 'plate_editor.dart';

String qualityLabel(PlateQuality q) => qualityLabelAr(q);

String statusLabel(PlatePayStatus s) => switch (s) {
      PlatePayStatus.paid => OS.paid,
      PlatePayStatus.deposit => OS.deposit,
      PlatePayStatus.unpaid => OS.unpaid,
    };

/// صفحة لوحة الترقيم — محرّر بتصميم المرجع في الأعلى (سيارة/دراجة، معاينة،
/// نوع اللوحة، الكاج، التركيب، مواد من المخزون، حساب السعر) وسجل العمليات أسفله.
class OwnerPlatesScreen extends StatefulWidget {
  final DatabaseService service;
  final String? ownerUid;
  final VoidCallback? onDashboard;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onDataChanged;

  const OwnerPlatesScreen({
    super.key,
    required this.service,
    required this.ownerUid,
    this.onDashboard,
    this.onOpenSettings,
    this.onDataChanged,
  });

  @override
  State<OwnerPlatesScreen> createState() => OwnerPlatesScreenState();
}

class OwnerPlatesScreenState extends State<OwnerPlatesScreen> {
  late PlatesRepository _repo;
  final _search = TextEditingController();
  final _editorKey = GlobalKey<PlateJobEditorState>();

  List<PlateJob> _jobs = const <PlateJob>[];
  PlateStats _stats = PlateStats.empty;
  PlateVehicle _vehicle = PlateVehicle.car;
  bool _loading = true;
  String? _error;
  PlatePayStatus? _status;
  int _seq = 0;

  bool get _allowed => widget.ownerUid != null && widget.ownerUid!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _repo = PlatesRepository(widget.service, ownerUid: widget.ownerUid);
    _load();
  }

  @override
  void didUpdateWidget(covariant OwnerPlatesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ownerUid != widget.ownerUid) {
      _repo = PlatesRepository(widget.service, ownerUid: widget.ownerUid);
      _load();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> reloadPublic() => _load();

  Future<void> _load() async {
    if (!_allowed) {
      setState(() {
        _loading = false;
        _jobs = const <PlateJob>[];
        _stats = PlateStats.empty;
      });
      return;
    }
    final seq = ++_seq;
    try {
      final jobs = await _repo.list(query: _search.text, status: _status);
      final stats = await _repo.stats();
      if (!mounted || seq != _seq) return;
      setState(() {
        _jobs = jobs;
        _stats = stats;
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

  Future<void> _openSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PlateSettingsSheet(repo: _repo),
    );
    // تحديث اللوغوهات داخل المحرّر بعد الإعدادات.
    _editorKey.currentState?.reload();
    _load();
  }

  Future<void> _openDetails(PlateJob job) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PlateDetailsSheet(repo: _repo, job: job),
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
            title: ot('لوحة الترقيم', 'Plaques'),
            icon: Icons.directions_car_filled_rounded,
            onMenu: widget.onDashboard,
            menuTooltip: ot('لوحة القيادة', 'Tableau de bord'),
            action: IconButton(
              tooltip: ot('إعدادات لوحة الترقيم', 'Paramètres des plaques'),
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
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(_error!,
                                style: TextStyle(color: appBad(c), fontSize: 12)),
                          ),
                        PlateJobEditor(
                          key: _editorKey,
                          repo: _repo,
                          initialVehicle: _vehicle,
                          onSaved: () async {
                            await _load();
                            widget.onDataChanged?.call();
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(OS.saved)),
                            );
                          },
                        ),
                        const SizedBox(height: 18),
                        _logHeader(c),
                        const SizedBox(height: 8),
                        _searchBar(c),
                        const SizedBox(height: 8),
                        _statusChips(c),
                        const SizedBox(height: 10),
                        if (_loading)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 30),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else if (_jobs.isEmpty)
                          EmptyState(
                            icon: Icons.directions_car_outlined,
                            message: OS.noResults,
                          )
                        else ...<Widget>[
                          for (final job in _jobs) ...<Widget>[
                            _jobCard(c, job),
                            const SizedBox(height: 8),
                          ],
                          _totals(c),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _logHeader(BuildContext c) {
    return Row(
      children: <Widget>[
        Icon(Icons.history_rounded, size: 16, color: appGold(c)),
        const SizedBox(width: 6),
        Text(
          ot('العمليات المسجّلة', 'Opérations enregistrées'),
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: appText(c)),
        ),
        const Spacer(),
        Text(
          '${_stats.count}',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: appMuted(c)),
        ),
      ],
    );
  }

  Widget _searchBar(BuildContext c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: appBorder(c)),
      ),
      child: TextField(
        controller: _search,
        textInputAction: TextInputAction.search,
        style: TextStyle(fontSize: 12, color: appText(c), fontWeight: FontWeight.w600),
        decoration: InputDecoration(
          hintText: ot('بحث بالاسم أو CIN أو رقم اللوحة', 'Rechercher...'),
          prefixIcon: Icon(Icons.search_rounded, size: 18, color: appMuted(c)),
          border: InputBorder.none,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onChanged: (_) => _load(),
      ),
    );
  }

  Widget _statusChips(BuildContext c) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          OwnerChip(
            label: OS.all,
            active: _status == null,
            onTap: () {
              setState(() => _status = null);
              _load();
            },
          ),
          for (final s in PlatePayStatus.values) ...<Widget>[
            const SizedBox(width: 6),
            OwnerChip(
              label: statusLabel(s),
              active: _status == s,
              onTap: () {
                setState(() => _status = _status == s ? null : s);
                _load();
              },
            ),
          ],
          const SizedBox(width: 6),
          OwnerChip(
            label: ot('سيارة', 'Voiture'),
            active: _vehicle == PlateVehicle.car,
            onTap: () {
              setState(() => _vehicle = PlateVehicle.car);
              _editorKey.currentState?.setVehicle(PlateVehicle.car);
            },
          ),
          const SizedBox(width: 6),
          OwnerChip(
            label: ot('دراجة', 'Moto'),
            active: _vehicle == PlateVehicle.motorcycle,
            onTap: () {
              setState(() => _vehicle = PlateVehicle.motorcycle);
              _editorKey.currentState?.setVehicle(PlateVehicle.motorcycle);
            },
          ),
        ],
      ),
    );
  }

  Widget _totals(BuildContext c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: appGoldHairline(c)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _totalCell(c, OS.sales, fmtMoney(_stats.totalSales), appEmerald(c)),
          ),
          Expanded(
            child: _totalCell(c, OS.collected, fmtMoney(_stats.totalPaid), appGold(c)),
          ),
          Expanded(
            child: _totalCell(c, OS.outstanding, fmtMoney(_stats.totalRemaining), appBad(c)),
          ),
        ],
      ),
    );
  }

  Widget _totalCell(BuildContext c, String label, String value, Color color) {
    return Column(
      children: <Widget>[
        Text(label, style: TextStyle(fontSize: 8.5, color: appMuted(c))),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            maxLines: 1,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: color),
          ),
        ),
      ],
    );
  }

  Widget _jobCard(BuildContext c, PlateJob j) {
    final statusColor = switch (j.status) {
      PlatePayStatus.paid => appGood(c),
      PlatePayStatus.deposit => appGold(c),
      PlatePayStatus.unpaid => const Color(0xFF1D6FD0),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openDetails(j),
          child: Row(
            children: <Widget>[
              MoroccanPlateBadge(
                vehicle: j.vehicle,
                digits: j.plateDigits,
                letters: j.plateLetters,
                latin: j.plateLatin,
                prefecture: j.platePrefecture,
                cage: j.cage,
                plateLogo: j.plateKind == PlateKind.logo,
                plateNo: j.plateNo,
                compact: true,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              statusLabel(j.status),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.w900,
                                  color: statusColor),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerEnd,
                            child: Text(
                              j.date,
                              textDirection: TextDirection.ltr,
                              style: TextStyle(fontSize: 9, color: appMuted(c)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      j.customerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w900, color: appText(c)),
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: 5,
                      runSpacing: 3,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        _tag(c, Icons.directions_car_filled_rounded,
                            vehicleLabelAr(j.vehicle).replaceFirst('لوحة ', '')),
                        if (j.cage != PlateCage.none)
                          _tag(c, cageIcon(j.cage), cageLabelAr(j.cage)),
                        if (j.installation) _tag(c, Icons.handyman_rounded, ot('تركيب', 'Pose')),
                        if (j.materialsCost > 0)
                          _tag(c, Icons.inventory_2_rounded, fmtMoney(j.materialsCost)),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 82),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        fmtMoney(j.total),
                        maxLines: 1,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w900, color: appText(c)),
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${ot('متبقي', 'Reste')} ${fmtMoney(j.remaining)}',
                        maxLines: 1,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                            fontSize: 8.5, fontWeight: FontWeight.w800, color: appMuted(c)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tag(BuildContext c, IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: appSurfaceHigh(c),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 10, color: appMuted(c)),
          const SizedBox(width: 3),
          Text(
            text,
            style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.w800, color: appMuted(c)),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════ تفاصيل العملية والأداءات ══════════════════════════

class _PlateDetailsSheet extends StatefulWidget {
  final PlatesRepository repo;
  final PlateJob job;
  const _PlateDetailsSheet({required this.repo, required this.job});

  @override
  State<_PlateDetailsSheet> createState() => _PlateDetailsSheetState();
}

class _PlateDetailsSheetState extends State<_PlateDetailsSheet> {
  late PlateJob _job = widget.job;
  List<PlatePayment> _payments = const <PlatePayment>[];
  List<PlateMaterial> _materials = const <PlateMaterial>[];
  PlateLogo? _logo;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _loadPayments();
  }

  Future<void> _loadPayments() async {
    final list = await widget.repo.payments(_job.uuid);
    final fresh = await widget.repo.get(_job.uuid);
    final materials = await widget.repo.materials(_job.uuid);
    final logo = _job.logoUuid.isEmpty ? null : await widget.repo.logo(_job.logoUuid);
    if (!mounted) return;
    setState(() {
      _payments = list;
      _materials = materials;
      _logo = logo;
      if (fresh != null) _job = fresh;
    });
  }

  Future<void> _addPayment() async {
    final controller = TextEditingController();
    final noteCtrl = TextEditingController();
    var method = 'نقداً';
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(OS.addPayment,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: OS.paymentAmount, suffixText: 'DH'),
                ),
                const SizedBox(height: 10),
                Text(ot('طريقة الدفع', 'Mode de paiement'),
                    style: TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w700, color: appMuted(ctx))),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final m in <String>['نقداً', 'تحويل بنكي', 'شيك'])
                      GestureDetector(
                        onTap: () => setLocal(() => method = m),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: method == m ? appEmerald(ctx) : appSurface(ctx),
                            borderRadius: BorderRadius.circular(999),
                            border:
                                Border.all(color: method == m ? appGold(ctx) : appBorder(ctx)),
                          ),
                          child: Text(
                            m,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: method == m ? kGoldLight : appText(ctx),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: noteCtrl,
                  decoration: InputDecoration(labelText: ot('ملاحظة (اختياري)', 'Remarque')),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(ot('إلغاء', 'Annuler'))),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ot('إضافة', 'Ajouter')),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final amount = parseAmount(controller.text) ?? 0;
    if (amount <= 0) return;
    final note = <String>[
      'طريقة الدفع: $method',
      if (noteCtrl.text.trim().isNotEmpty) noteCtrl.text.trim(),
    ].join(' · ');
    try {
      await widget.repo.addPayment(
        jobUuid: _job.uuid,
        amount: amount,
        date: isoDate(DateTime.now()),
        note: note,
      );
      _changed = true;
      await _loadPayments();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _deletePayment(PlatePayment p) async {
    final ok = await ownerConfirm(context, OS.deleteConfirm);
    if (!ok) return;
    await widget.repo.deletePayment(p.uuid);
    _changed = true;
    await _loadPayments();
  }

  Future<void> _deleteJob() async {
    final ok = await ownerConfirm(context, '${OS.deleteOperation}؟\n${OS.deleteConfirm}');
    if (!ok) return;
    await widget.repo.deleteJob(_job.uuid);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _edit() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.94),
        decoration: BoxDecoration(
          color: appSurface(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      OS.editOperation,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w900,
                          color: appText(context)),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              PlateJobEditor(
                repo: widget.repo,
                job: _job,
                embedded: false,
                onSaved: () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved == true) {
      _changed = true;
      await _loadPayments();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: OS.details,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            tooltip: OS.editOperation,
            onPressed: _edit,
            icon: const Icon(Icons.edit_rounded, size: 20),
          ),
          IconButton(
            tooltip: OS.deleteOperation,
            onPressed: _deleteJob,
            icon: Icon(Icons.delete_outline_rounded, size: 20, color: appBad(c)),
          ),
        ],
      ),
      onClose: () => Navigator.of(context).pop(_changed),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Center(
            child: MoroccanPlateBadge(
              vehicle: _job.vehicle,
              digits: _job.plateDigits,
              letters: _job.plateLetters,
              latin: _job.plateLatin,
              prefecture: _job.platePrefecture,
              cage: _job.cage,
              plateLogo: _job.plateKind == PlateKind.logo,
              logoB64: _logo?.dataB64,
              plateNo: _job.plateNo,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(child: _kv(c, OS.customer, _job.customerName)),
              Expanded(child: _kv(c, OS.cin, _job.cin.isEmpty ? '—' : _job.cin)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                  child: _kv(c, ot('نوع المركبة', 'Véhicule'), vehicleLabelAr(_job.vehicle))),
              Expanded(child: _kv(c, ot('نوع اللوحة', 'Type'), _kindLabel(_job.plateKind))),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(child: _kv(c, OS.quality, qualityLabel(_job.quality))),
              Expanded(child: _kv(c, ot('الكاج', 'Cage'), cageLabelAr(_job.cage))),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _kv(
                  c,
                  ot('خدمة التركيب', 'Pose'),
                  _job.installation ? ot('نعم', 'Oui') : ot('لا', 'Non'),
                ),
              ),
              Expanded(child: _kv(c, OS.date, _job.date)),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: appBorder(c)),
            ),
            child: Row(
              children: <Widget>[
                Expanded(child: _kv(c, OS.total, fmtMoney(_job.total))),
                Expanded(child: _kv(c, OS.paidAmount, fmtMoney(_job.paid))),
                Expanded(child: _kv(c, OS.remaining, fmtMoney(_job.remaining))),
              ],
            ),
          ),
          if (_materials.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            SectionHeader(icon: Icons.inventory_2_rounded,
                title: ot('مواد مستعملة من المخزون', 'Matériaux du stock')),
            const SizedBox(height: 6),
            for (final m in _materials)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.check_circle_outline_rounded, size: 14, color: appGold(c)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${m.name} · ${fmtNumber(m.qty)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: appText(c)),
                      ),
                    ),
                    Text(
                      fmtMoney(m.cost),
                      textDirection: TextDirection.ltr,
                      style:
                          TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: appEmerald(c)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text(
              '${ot('تكلفة المواد', 'Coût matériaux')}: ${ownerLtr(fmtMoney(_job.materialsCost))}',
              style: TextStyle(fontSize: 10.5, color: appMuted(c)),
            ),
          ],
          if ((_job.notes ?? '').trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Text(_job.notes!, style: TextStyle(fontSize: 12, color: appMuted(c), height: 1.5)),
          ],
          const SizedBox(height: 16),
          SectionHeader(icon: Icons.payments_rounded, title: OS.payments),
          const SizedBox(height: 8),
          if (_payments.isEmpty)
            Text(ot('لا توجد دفعات بعد', 'Aucun paiement'),
                style: TextStyle(fontSize: 11.5, color: appMuted(c))),
          ..._payments.map(
            (p) => ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.check_circle_outline_rounded, size: 18, color: appGood(c)),
              title: Text(fmtMoney(p.amount),
                  textDirection: TextDirection.ltr,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: appText(c))),
              subtitle: Text('${p.date}${p.note == null ? '' : ' · ${p.note}'}',
                  style: TextStyle(fontSize: 10.5, color: appMuted(c))),
              trailing: IconButton(
                onPressed: () => _deletePayment(p),
                icon: Icon(Icons.close_rounded, size: 16, color: appBad(c)),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SecondaryButton(label: OS.addPayment, icon: Icons.add_card_rounded, onPressed: _addPayment),
        ],
      ),
    );
  }

  String _kindLabel(PlateKind kind) => kind == PlateKind.logo
      ? ot('بلوغو', 'Logo')
      : ot('عادية', 'Normale');

  Widget _kv(BuildContext c, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label,
            style: TextStyle(fontSize: 9.5, color: appMuted(c), fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: appText(c))),
      ],
    );
  }
}
