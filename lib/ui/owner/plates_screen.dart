import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/demo_session.dart';
import '../../data/plate_ledger_link.dart';
import '../../data/goods_repository.dart';
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';
import 'plate_editor.dart';
import 'plate_job_form.dart';

String qualityLabel(PlateQuality q) => qualityLabelAr(q);

String statusLabel(PlatePayStatus s) => switch (s) {
      PlatePayStatus.paid => OS.paid,
      PlatePayStatus.deposit => OS.deposit,
      PlatePayStatus.unpaid => OS.unpaid,
    };

/// صفحة لوحة الترقيم — دفتر العمليات أولاً: بحث، فلاتر، وبطاقات العمليات.
/// لا تُعرض الاستمارة هنا إطلاقاً؛ تُفتح شاشة كاملة بزر «+ عملية جديدة».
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

  List<PlateJob> _jobs = const <PlateJob>[];
  PlateStats _stats = PlateStats.empty;
  bool _loading = true;
  String? _error;
  PlatePayStatus? _status;
  PlateVehicle? _vehicle;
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
      final jobs = await _repo.list(
        query: _search.text,
        status: _status,
        vehicle: _vehicle,
      );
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
    await _load();
  }

  Future<void> _openForm({PlateJob? job}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => PlateJobFormScreen(
          repo: _repo,
          job: job,
          initialVehicle: _vehicle ?? PlateVehicle.car,
        ),
      ),
    );
    if (saved == true) {
      await _load();
      widget.onDataChanged?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(OS.saved)),
      );
    } else {
      await _load();
    }
  }

  Future<void> _openDetails(PlateJob job) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PlateDetailsSheet(
        repo: _repo,
        job: job,
        onEdit: () async {
          Navigator.of(context).pop(false);
          await _openForm(job: job);
        },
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
                        _newJobButton(c),
                        const SizedBox(height: 10),
                        _searchBar(c),
                        const SizedBox(height: 8),
                        _vehicleChips(c),
                        const SizedBox(height: 6),
                        _statusChips(c),
                        const SizedBox(height: 12),
                        Row(
                          children: <Widget>[
                            Icon(Icons.history_rounded, size: 16, color: appGold(c)),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                ot('العمليات المسجّلة', 'Opérations enregistrées'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w900,
                                  color: appText(c),
                                ),
                              ),
                            ),
                            Text(
                              '${_jobs.length}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                                color: appMuted(c),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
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
                          const SizedBox(height: 6),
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

  Widget _newJobButton(BuildContext c) {
    return SizedBox(
      height: 52,
      child: FilledButton.icon(
        onPressed: () => _openForm(),
        icon: const Icon(Icons.add_rounded, size: 22),
        label: Text(
          ot('عملية جديدة', 'Nouvelle opération'),
          style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900),
        ),
        style: FilledButton.styleFrom(
          backgroundColor: appEmerald(c),
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: appGold(c), width: 1.2),
          ),
        ),
      ),
    );
  }

  Widget _searchBar(BuildContext c) {
    return TextField(
      controller: _search,
      textInputAction: TextInputAction.search,
      onChanged: (_) => _load(),
      decoration: InputDecoration(
        hintText: ot('ابحث بالاسم أو CIN أو رقم اللوحة…', 'Nom, CIN ou n° de plaque…'),
        isDense: true,
        prefixIcon: Icon(Icons.search_rounded, size: 20, color: appMuted(c)),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                onPressed: () {
                  _search.clear();
                  _load();
                },
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
      ),
    );
  }

  Widget _vehicleChips(BuildContext c) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        OwnerChip(
          label: ot('الكل', 'Tout'),
          active: _vehicle == null,
          onTap: () {
            setState(() => _vehicle = null);
            _load();
          },
        ),
        OwnerChip(
          label: ot('سيارات', 'Voitures'),
          icon: Icons.directions_car_filled_rounded,
          active: _vehicle == PlateVehicle.car,
          onTap: () {
            setState(() => _vehicle = PlateVehicle.car);
            _load();
          },
        ),
        OwnerChip(
          label: ot('دراجات', 'Motos'),
          icon: Icons.two_wheeler_rounded,
          active: _vehicle == PlateVehicle.motorcycle,
          onTap: () {
            setState(() => _vehicle = PlateVehicle.motorcycle);
            _load();
          },
        ),
      ],
    );
  }

  Widget _statusChips(BuildContext c) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        OwnerChip(
          label: ot('كل الحالات', 'Tous'),
          active: _status == null,
          onTap: () {
            setState(() => _status = null);
            _load();
          },
        ),
        OwnerChip(
          label: OS.paid,
          active: _status == PlatePayStatus.paid,
          onTap: () {
            setState(() => _status = PlatePayStatus.paid);
            _load();
          },
        ),
        OwnerChip(
          label: OS.deposit,
          active: _status == PlatePayStatus.deposit,
          onTap: () {
            setState(() => _status = PlatePayStatus.deposit);
            _load();
          },
        ),
        OwnerChip(
          label: OS.unpaid,
          active: _status == PlatePayStatus.unpaid,
          onTap: () {
            setState(() => _status = PlatePayStatus.unpaid);
            _load();
          },
        ),
      ],
    );
  }

  Widget _totals(BuildContext c) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _totalCell(c, OS.totalAll, fmtMoney(_stats.totalSales), appText(c)),
          ),
          Expanded(
            child: _totalCell(c, OS.paidAmount, fmtMoney(_stats.totalPaid), appGood(c)),
          ),
          Expanded(
            child: _totalCell(c, OS.remaining, fmtMoney(_stats.totalRemaining), appBad(c)),
          ),
        ],
      ),
    );
  }

  Widget _totalCell(BuildContext c, String label, String value, Color color) {
    return Column(
      children: <Widget>[
        Text(label, style: TextStyle(fontSize: 9, color: appMuted(c))),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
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
    final vehicleText = j.vehicle == PlateVehicle.car
        ? ot('سيارة', 'Voiture')
        : ot('دراجة نارية', 'Moto');
    final vehicleLine = <String>[
      vehicleText,
      if (j.brand.trim().isNotEmpty) j.brand.trim(),
      if (j.model.trim().isNotEmpty) j.model.trim(),
    ].join(' · ');
    return Container(
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _openDetails(j),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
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
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  j.customerName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w900,
                                    color: appText(c),
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: statusColor.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  statusLabel(j.status),
                                  style: TextStyle(
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.w900,
                                    color: statusColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${OS.cin}: ${j.cin.isEmpty ? '—' : j.cin}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textDirection: TextDirection.rtl,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: appMuted(c),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            vehicleLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: appMuted(c),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            j.plateNo.isEmpty ? '—' : j.plateNo,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textDirection: TextDirection.rtl,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: appGold(c),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    _tag(c, cageIcon(j.cage), cageLabelAr(j.cage)),
                    if (j.installation) ...<Widget>[
                      const SizedBox(width: 5),
                      _tag(c, Icons.handyman_rounded, ot('تركيب', 'Pose')),
                    ],
                    const Spacer(),
                    Text(
                      j.date,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(fontSize: 9, color: appMuted(c)),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Divider(height: 1, color: appBorder(c)),
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _amountCell(c, OS.total, j.total, appText(c)),
                    ),
                    Expanded(
                      child: _amountCell(c, OS.paidAmount, j.paid, appGood(c)),
                    ),
                    Expanded(
                      child: _amountCell(c, OS.remaining, j.remaining, appBad(c)),
                    ),
                    Icon(Icons.chevron_left_rounded, size: 18, color: appMuted(c)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _amountCell(BuildContext c, String label, double value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: TextStyle(fontSize: 8.5, color: appMuted(c))),
        const SizedBox(height: 1),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            fmtMoney(value),
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: color),
          ),
        ),
      ],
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
  final Future<void> Function()? onEdit;

  const _PlateDetailsSheet({required this.repo, required this.job, this.onEdit});

  @override
  State<_PlateDetailsSheet> createState() => _PlateDetailsSheetState();
}

class _PlateDetailsSheetState extends State<_PlateDetailsSheet> {
  late PlateJob _job = widget.job;
  List<PlatePayment> _payments = const <PlatePayment>[];
  List<PlateMaterial> _materials = const <PlateMaterial>[];
  PlateStock? _logo;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _loadPayments();
    _loadLogo();
  }

  Future<void> _loadLogo() async {
    if (_job.logoUuid.isEmpty) return;
    // اللوغو منتج حقيقي من صفحة السلع (لا مكتبة منفصلة داخل الترقيم).
    final options = await widget.repo.goodsOptions(
      section: GoodsSection.cages,
      roles: const <String>[GoodsPlateRole.logo],
    );
    if (!mounted) return;
    PlateStock? match;
    for (final o in options) {
      if (o.goodsUuid == _job.logoUuid) match = o;
    }
    setState(() => _logo = match);
  }

  Future<void> _loadPayments() async {
    final pays = await widget.repo.payments(_job.uuid);
    final mats = await widget.repo.materials(_job.uuid);
    final fresh = await widget.repo.get(_job.uuid);
    if (!mounted) return;
    setState(() {
      _payments = pays;
      _materials = mats;
      if (fresh != null) _job = fresh;
    });
  }

  Future<void> _addPayment() async {
    final amount = TextEditingController();
    final date = DateTime.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(OS.addPayment),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: OS.paidAmount, isDense: true),
              ),
              const SizedBox(height: 8),
              OwnerDateField(date: date, onChanged: (d) => setLocal(() {})),
            ],
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
            TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final value = double.tryParse(amount.text.replaceAll(',', '.')) ?? 0;
    if (value <= 0) return;
    await widget.repo.addPayment(
      jobUuid: _job.uuid,
      amount: value,
      date: '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}',
    );
    _changed = true;
    await _syncDemoLedger();
    await _loadPayments();
  }

  /// وضع التجربة: مزامنة المقبوض مع المحل/البنك (الفرق فقط).
  Future<void> _syncDemoLedger() async {
    if (!DemoSession.instance.active.value) return;
    final fresh = await widget.repo.get(_job.uuid);
    if (fresh == null) return;
    await PlateLedgerLink.sync(service: widget.repo.service, job: fresh);
  }

  Future<void> _deletePayment(PlatePayment p) async {
    final ok = await ownerConfirm(context, '${ot('حذف الدفعة', 'Supprimer le paiement')}؟');
    if (!ok) return;
    await widget.repo.deletePayment(p.uuid);
    _changed = true;
    await _syncDemoLedger();
    await _loadPayments();
  }

  Future<void> _deleteJob() async {
    final ok = await ownerConfirm(context, '${OS.deleteOperation}؟\n${OS.deleteConfirm}');
    if (!ok) return;
    if (DemoSession.instance.active.value) {
      await PlateLedgerLink.unpost(service: widget.repo.service, job: _job);
    }
    await widget.repo.deleteJob(_job.uuid);
    if (!mounted) return;
    Navigator.of(context).pop(true);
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
            onPressed: () async {
              final edit = widget.onEdit;
              if (edit != null) {
                await edit();
              }
            },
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
              logoB64: _logo?.imageB64,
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
          if (_job.phone.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            _kv(c, ot('الهاتف', 'Téléphone'), _job.phone),
          ],
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(child: _kv(c, ot('نوع المركبة', 'Véhicule'), vehicleLabelAr(_job.vehicle))),
              Expanded(
                child: _kv(
                  c,
                  ot('الماركة / الموديل', 'Marque / Modèle'),
                  <String>[
                    if (_job.brand.trim().isNotEmpty) _job.brand.trim(),
                    if (_job.model.trim().isNotEmpty) _job.model.trim(),
                  ].join(' · ').ifEmpty('—'),
                ),
              ),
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
                  _job.installation
                      ? '${ot('نعم', 'Oui')} · ${ownerLtr(fmtMoney(_job.installationPrice))}'
                      : ot('لا', 'Non'),
                ),
              ),
              Expanded(
                child: _kv(c, ot('عدد اللوحات', 'Plaques'), '${_job.plateCount}'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(child: _kv(c, ot('رقم اللوحة', 'N° plaque'), _job.plateNo.ifEmpty('—'))),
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
            SectionHeader(
              icon: Icons.inventory_2_rounded,
              title: ot('مواد مستعملة من المخزون', 'Matériaux du stock'),
            ),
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
                        '${m.name} · ${fmtNumber(m.qty)}'
                        '${m.role == PlateMaterialRole.extra ? '' : ' (${PlateMaterialRole.label(m.role)})'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: appText(c)),
                      ),
                    ),
                    Text(
                      fmtMoney(m.cost),
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: appEmerald(c),
                      ),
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
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800, color: appText(c))),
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

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
