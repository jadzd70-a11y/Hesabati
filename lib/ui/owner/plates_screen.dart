import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/owner_access.dart';
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../widgets.dart';
import 'owner_strings.dart';
import 'owner_widgets.dart';

enum _Period { all, today, week, month, custom }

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

  _Period _period = _Period.all;
  PlatePayStatus? _status;
  PlateQuality? _quality;
  DateTimeRange? _custom;
  DateTime _today = DateTime.now();
  int _periodSeq = 0;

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
      _jobs = const <PlateJob>[];
      _stats = PlateStats.empty;
      _load();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  (String?, String?) get _range {
    final now = DateTime.now();
    String d(DateTime x) => isoDate(x);
    switch (_period) {
      case _Period.all:
        return (null, null);
      case _Period.today:
        return (d(now), d(now));
      case _Period.week:
        return (d(now.subtract(const Duration(days: 6))), d(now));
      case _Period.month:
        return (d(DateTime(now.year, now.month, 1)), d(now));
      case _Period.custom:
        final r = _custom;
        if (r == null) return (null, null);
        return (d(r.start), d(r.end));
    }
  }

  /// إعادة تحميل من الغلاف الرئيسي (بعد أي تغيير مالي أو مزامنة).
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
    final seq = ++_periodSeq;
    try {
      final range = _range;
      final jobs = await _repo.list(
        query: _search.text,
        from: range.$1,
        to: range.$2,
        status: _status,
        quality: _quality,
      );
      final stats = await _repo.stats(from: range.$1, to: range.$2);
      if (!mounted || seq != _periodSeq) return;
      setState(() {
        _jobs = jobs;
        _stats = stats;
        _loading = false;
        _error = null;
        _today = DateTime.now();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  void _notify() => widget.onDataChanged?.call();

  Future<void> _openForm({PlateJob? job}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PlateJobForm(repo: _repo, job: job),
    );
    if (saved == true) {
      await _load();
      _notify();
    }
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
      _notify();
    }
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2, 12, 31),
      initialDateRange: _custom,
    );
    if (picked == null) return;
    setState(() {
      _custom = picked;
      _period = _Period.custom;
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: appBg(context),
      body: Column(
        children: [
          UnifiedPageHeader(
            title: OS.platesTitle,
            subtitle: OS.ownerOnly,
            icon: Icons.confirmation_number_rounded,
            onLeading: widget.onDashboard,
            onSettings: widget.onOpenSettings,
          ),
          Expanded(
            child: !_allowed
                ? EmptyState(
                    icon: Icons.lock_outline_rounded,
                    message: OS.ownerOnly,
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 110),
                      children: [
                        _statsGrid(context),
                        const SizedBox(height: 12),
                        _filters(context),
                        const SizedBox(height: 12),
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(_error!,
                                style: TextStyle(color: appBad(context), fontSize: 12)),
                          ),
                        if (_loading)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else if (_jobs.isEmpty)
                          EmptyState(icon: Icons.receipt_long_rounded, message: OS.noResults)
                        else
                          ..._jobs.map((j) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _jobCard(context, j),
                              )),
                      ],
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButton: _allowed
          ? FloatingActionButton.extended(
              onPressed: () => _openForm(),
              backgroundColor: kEmerald,
              foregroundColor: kGoldLight,
              icon: const Icon(Icons.add_rounded),
              label: Text(OS.newOperation,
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
            label: OS.count,
            value: '${_stats.count}',
            icon: Icons.receipt_long_rounded,
            color: appEmerald(c),
          ),
        ),
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.sales,
            value: fmtMoney(_stats.totalSales),
            icon: Icons.sell_rounded,
            color: appGold(c),
          ),
        ),
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.collected,
            value: fmtMoney(_stats.totalPaid),
            icon: Icons.payments_rounded,
            color: appGood(c),
          ),
        ),
        SizedBox(
          width: width,
          child: OwnerStatCard(
            label: OS.outstanding,
            value: fmtMoney(_stats.totalRemaining),
            icon: Icons.pending_actions_rounded,
            color: appBad(c),
          ),
        ),
      ],
    );
  }

  Widget _filters(BuildContext c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          style: TextStyle(fontSize: 13, color: appText(c), fontWeight: FontWeight.w600),
          decoration: InputDecoration(
            hintText: OS.search,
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
              for (final p in _Period.values)
                if (p != _Period.custom)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: OwnerChip(
                      label: switch (p) {
                        _Period.all => OS.periodAll,
                        _Period.today => OS.periodToday,
                        _Period.week => OS.periodWeek,
                        _Period.month => OS.periodMonth,
                        _Period.custom => OS.periodCustom,
                      },
                      active: _period == p,
                      onTap: () {
                        setState(() => _period = p);
                        _load();
                      },
                    ),
                  ),
              OwnerChip(
                label: OS.periodCustom,
                active: _period == _Period.custom,
                onTap: _pickCustomRange,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              OwnerChip(
                label: OS.all,
                active: _status == null,
                onTap: () {
                  setState(() => _status = null);
                  _load();
                },
              ),
              for (final st in PlatePayStatus.values)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: OwnerChip(
                    label: statusLabel(st),
                    active: _status == st,
                    onTap: () {
                      setState(() => _status = st);
                      _load();
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              OwnerChip(
                label: OS.all,
                active: _quality == null,
                onTap: () {
                  setState(() => _quality = null);
                  _load();
                },
              ),
              for (final q in PlateQuality.values)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: OwnerChip(
                    label: qualityLabel(q),
                    active: _quality == q,
                    onTap: () {
                      setState(() => _quality = q);
                      _load();
                    },
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _jobCard(BuildContext c, PlateJob j) {
    final statusColor = switch (j.status) {
      PlatePayStatus.paid => appGood(c),
      PlatePayStatus.deposit => appGold(c),
      PlatePayStatus.unpaid => appBad(c),
    };
    return PremiumCard(
      padding: const EdgeInsets.all(12),
      child: InkWell(
        onTap: () => _openDetails(j),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _plateBadge(c, j.plateNo),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        j.customerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, color: appText(c)),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${j.date}${j.cin.isEmpty ? '' : ' · ${j.cin}'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10.5, color: appMuted(c)),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                  ),
                  child: Text(
                    statusLabel(j.status),
                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: statusColor),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _money(c, OS.total, fmtMoney(j.total), appText(c)),
                ),
                Expanded(child: _money(c, OS.paidAmount, fmtMoney(j.paid), appGood(c))),
                Expanded(child: _money(c, OS.remaining, fmtMoney(j.remaining), j.remaining > 0 ? appBad(c) : appGood(c))),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.workspace_premium_rounded, size: 13, color: appGold(c)),
                const SizedBox(width: 5),
                Text(
                  qualityLabel(j.quality),
                  style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: appMuted(c)),
                ),
                const Spacer(),
                Icon(Icons.chevron_left_rounded, size: 18, color: appMuted(c)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _money(BuildContext c, String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 9.5, color: appMuted(c), fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: color)),
      ],
    );
  }

  Widget _plateBadge(BuildContext c, String plate) {
    return Container(
      width: 86,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: nightOf(c) ? const Color(0xFF20303A) : const Color(0xFFF2F2F2),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: appGold(c), width: 1.4),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('MAROC', style: TextStyle(fontSize: 6.5, letterSpacing: 1, color: appMuted(c))),
          Text(
            plate,
            textDirection: TextDirection.ltr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.4,
              color: appText(c),
            ),
          ),
        ],
      ),
    );
  }
}

String qualityLabel(PlateQuality q) => switch (q) {
      PlateQuality.frenchLayer => OS.frenchLayer,
      PlateQuality.germanLayer => OS.germanLayer,
      PlateQuality.germanPaint => OS.germanPaint,
      PlateQuality.frenchPaint => OS.frenchPaint,
    };

String statusLabel(PlatePayStatus s) => switch (s) {
      PlatePayStatus.paid => OS.paid,
      PlatePayStatus.deposit => OS.deposit,
      PlatePayStatus.unpaid => OS.unpaid,
    };

// ══════════════════════════ نموذج الإضافة/التعديل ══════════════════════════

class _PlateJobForm extends StatefulWidget {
  final PlatesRepository repo;
  final PlateJob? job;
  const _PlateJobForm({required this.repo, this.job});

  @override
  State<_PlateJobForm> createState() => _PlateJobFormState();
}

class _PlateJobFormState extends State<_PlateJobForm> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _cin;
  late final TextEditingController _plate;
  late final TextEditingController _total;
  late final TextEditingController _paid;
  late final TextEditingController _notes;
  late PlateQuality _quality;
  late DateTime _date;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final j = widget.job;
    _name = TextEditingController(text: j?.customerName ?? '');
    _cin = TextEditingController(text: j?.cin ?? '');
    _plate = TextEditingController(text: j?.plateNo ?? '');
    _total = TextEditingController(text: j == null ? '' : j.total.toStringAsFixed(2));
    _paid = TextEditingController(text: j == null ? '' : j.paid.toStringAsFixed(2));
    _notes = TextEditingController(text: j?.notes ?? '');
    _quality = j?.quality ?? PlateQuality.frenchLayer;
    _date = j == null ? DateTime.now() : parseIso(j.date);
  }

  @override
  void dispose() {
    _name.dispose();
    _cin.dispose();
    _plate.dispose();
    _total.dispose();
    _paid.dispose();
    _notes.dispose();
    super.dispose();
  }

  double get _totalVal => parseAmount(_total.text) ?? 0;
  double get _paidVal => parseAmount(_paid.text) ?? 0;

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final draft = PlateJobDraft(
        date: isoDate(_date),
        customerName: _name.text.trim(),
        cin: _cin.text.trim(),
        plateNo: _plate.text.trim().toUpperCase(),
        quality: _quality,
        total: _totalVal,
        paid: _paidVal,
        notes: _notes.text,
      );
      if (widget.job == null) {
        await widget.repo.createJob(draft);
      } else {
        await widget.repo.updateJob(widget.job!.uuid, draft);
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
    final remaining = (_totalVal - _paidVal).clamp(0, double.infinity);
    return OwnerSheet(
      title: widget.job == null ? OS.newOperation : OS.editOperation,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ownerLabel(c, OS.date),
            OwnerDateField(
              date: _date,
              onChanged: (d) => setState(() => _date = d),
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: OS.customer, isDense: true),
              validator: (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _cin,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: OS.cin, isDense: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _plate,
                    textCapitalization: TextCapitalization.characters,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: OS.plateNo, isDense: true),
                    validator: (v) => (v == null || v.trim().isEmpty) ? OS.requiredField : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            InputDecorator(
              decoration: InputDecoration(labelText: OS.quality, isDense: true),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<PlateQuality>(
                  value: _quality,
                  isExpanded: true,
                  isDense: true,
                  items: [
                    for (final q in PlateQuality.values)
                      DropdownMenuItem(
                        value: q,
                        child: Text(qualityLabel(q),
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      ),
                  ],
                  onChanged: (v) => setState(() => _quality = v ?? PlateQuality.frenchLayer),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _total,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: OS.total, suffixText: 'DH', isDense: true),
                    onChanged: (_) => setState(() {}),
                    validator: (v) {
                      final n = parseAmount(v ?? '');
                      if (n == null || n < 0) return OS.requiredField;
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _paid,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: OS.paidAmount, suffixText: 'DH', isDense: true),
                    onChanged: (_) => setState(() {}),
                    validator: (v) {
                      final n = parseAmount(v ?? '');
                      if (n == null || n < 0) return OS.requiredField;
                      if (n > _totalVal + 0.005) return ot('يتجاوز الإجمالي', 'Dépasse le total');
                      return null;
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: appSurfaceHigh(c),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: appBorder(c)),
              ),
              child: Row(
                children: [
                  Text('${OS.remaining}: ',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: appMuted(c))),
                  Text(
                    fmtMoney(remaining),
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: appText(c)),
                  ),
                  const Spacer(),
                  Text(
                    statusLabel(PlatePayStatus.compute(total: _totalVal, paid: _paidVal)),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: appGold(c),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _notes,
              maxLines: 2,
              decoration: InputDecoration(labelText: OS.notes, isDense: true),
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
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _loadPayments();
  }

  Future<void> _loadPayments() async {
    final list = await widget.repo.payments(_job.uuid);
    final fresh = await widget.repo.get(_job.uuid);
    if (!mounted) return;
    setState(() {
      _payments = list;
      if (fresh != null) _job = fresh;
    });
  }

  Future<void> _addPayment() async {
    final controller = TextEditingController();
    final amount = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(OS.addPayment, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: OS.paymentAmount, suffixText: 'DH'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ot('إلغاء', 'Annuler'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, parseAmount(controller.text)),
            child: Text(ot('إضافة', 'Ajouter')),
          ),
        ],
      ),
    );
    if (amount == null || amount <= 0) return;
    try {
      await widget.repo.addPayment(jobUuid: _job.uuid, amount: amount, date: isoDate(DateTime.now()));
      _changed = true;
      await _loadPayments();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _deletePayment(PlatePayment p) async {
    final ok = await _confirm(OS.deleteConfirm);
    if (!ok) return;
    await widget.repo.deletePayment(p.uuid);
    _changed = true;
    await _loadPayments();
  }

  Future<void> _deleteJob() async {
    final ok = await _confirm('${OS.deleteOperation}؟\n${OS.deleteConfirm}');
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
      builder: (_) => _PlateJobForm(repo: widget.repo, job: _job),
    );
    if (saved == true) {
      _changed = true;
      await _loadPayments();
    }
  }

  Future<bool> _confirm(String message) => ownerConfirm(context, message);

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: OS.details,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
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
        children: [
          Row(
            children: [
              Expanded(
                child: _kv(c, OS.customer, _job.customerName),
              ),
              Expanded(child: _kv(c, OS.cin, _job.cin.isEmpty ? '—' : _job.cin)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: _kv(c, OS.plateNo, _job.plateNo)),
              Expanded(child: _kv(c, OS.quality, qualityLabel(_job.quality))),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: _kv(c, OS.date, _job.date)),
              Expanded(child: _kv(c, OS.payStatus, statusLabel(_job.status))),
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
              children: [
                Expanded(child: _kv(c, OS.total, fmtMoney(_job.total))),
                Expanded(child: _kv(c, OS.paidAmount, fmtMoney(_job.paid))),
                Expanded(child: _kv(c, OS.remaining, fmtMoney(_job.remaining))),
              ],
            ),
          ),
          if ((_job.notes ?? '').trim().isNotEmpty) ...[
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

  Widget _kv(BuildContext c, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 9.5, color: appMuted(c), fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: appText(c))),
      ],
    );
  }
}
