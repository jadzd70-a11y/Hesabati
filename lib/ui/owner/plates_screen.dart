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
  PlateQuality? _quality;
  DateTime? _from;
  DateTime? _to;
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

  (String?, String?) get _range => (
        _from == null ? null : isoDate(_from!),
        _to == null ? null : isoDate(_to!),
      );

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

  Future<void> _pickDate({required bool isFrom}) async {
    final now = DateTime.now();
    final current = isFrom ? _from : _to;
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        _from = picked;
        if (_to != null && _to!.isBefore(picked)) _to = picked;
      } else {
        _to = picked;
        if (_from != null && _from!.isAfter(picked)) _from = picked;
      }
    });
    await _load();
  }

  void _clearDates() {
    setState(() {
      _from = null;
      _to = null;
    });
    _load();
  }

  /// إحصاءات اليوم/الشهر/السنة (أيقونة المخطّط في الترويسة).
  Future<void> _openStatsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PlateStatsSheet(repo: _repo),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: appBg(context),
      body: Column(
        children: <Widget>[
          OwnerPageHeader(
            title: OS.platesTitle,
            icon: Icons.directions_car_filled_rounded,
            onMenu: widget.onDashboard,
            menuTooltip: 'لوحة القيادة',
            action: IconButton(
              onPressed: _allowed ? _openStatsSheet : null,
              tooltip: OS.statsTitle,
              icon: const Icon(Icons.bar_chart_rounded, color: kGoldLight, size: 23),
            ),
          ),
          Expanded(
            child: !_allowed
                ? EmptyState(icon: Icons.lock_outline_rounded, message: OS.ownerOnly)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 26),
                      children: <Widget>[
                        _statsStrip(context),
                        const SizedBox(height: 12),
                        OwnerPrimaryAction(
                          label: OS.newOperationFull,
                          onTap: () => _openForm(),
                        ),
                        const SizedBox(height: 12),
                        _searchField(context),
                        const SizedBox(height: 10),
                        _filtersRow(context),
                        const SizedBox(height: 8),
                        _statusChips(context),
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
                        else ...<Widget>[
                          ..._jobs.map((j) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _jobCard(context, j),
                              )),
                          const SizedBox(height: 4),
                          OwnerSummaryBar(
                            text: '${OS.totalOperations}: ${_stats.count} ${OS.operationUnit}',
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _statsStrip(BuildContext c) {
    return OwnerStatsStrip(
      items: <OwnerStatItem>[
        OwnerStatItem(
          icon: Icons.directions_car_filled_rounded,
          value: '${_stats.count}',
          label: OS.count,
          color: appEmerald(c),
        ),
        OwnerStatItem(
          icon: Icons.monetization_on_rounded,
          value: fmtMoney(_stats.totalSales),
          label: OS.totalAll,
          color: appGold(c),
        ),
        OwnerStatItem(
          icon: Icons.handshake_rounded,
          value: fmtMoney(_stats.totalPaid),
          label: OS.collected,
          color: appGood(c),
        ),
        OwnerStatItem(
          icon: Icons.schedule_rounded,
          value: fmtMoney(_stats.totalRemaining),
          label: OS.outstanding,
          color: appBad(c),
        ),
      ],
    );
  }

  Widget _searchField(BuildContext c) {
    return TextField(
      controller: _search,
      textInputAction: TextInputAction.search,
      style: TextStyle(fontSize: 13, color: appText(c), fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        hintText: OS.search,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                onPressed: () {
                  _search.clear();
                  _load();
                },
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
        isDense: true,
      ),
      onChanged: (_) => _load(),
    );
  }

  Widget _filtersRow(BuildContext c) {
    return Row(
      children: <Widget>[
        Expanded(
          flex: 3,
          child: _qualityDropdown(c),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 4,
          child: OwnerDateRangeBox(
            label: OS.fromDate,
            value: _from == null ? OS.all : isoDate(_from!),
            onTap: () => _pickDate(isFrom: true),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 4,
          child: OwnerDateRangeBox(
            label: OS.toDate,
            value: _to == null ? OS.all : isoDate(_to!),
            onTap: () => _pickDate(isFrom: false),
          ),
        ),
      ],
    );
  }

  Widget _qualityDropdown(BuildContext c) {
    return Material(
      color: appSurface(c),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          final picked = await showModalBottomSheet<Object>(
            context: context,
            backgroundColor: Colors.transparent,
            builder: (_) => OwnerSheet(
              title: OS.quality,
              child: Column(
                children: <Widget>[
                  _qualityOption(context, const _AllQualities(), OS.all),
                  for (final q in PlateQuality.values) _qualityOption(context, q, qualityLabel(q)),
                ],
              ),
            ),
          );
          if (!mounted || picked == null) return;
          final next = picked is _AllQualities ? null : picked as PlateQuality;
          if (next == _quality) return;
          setState(() => _quality = next);
          await _load();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: appBorder(c)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(OS.qualityShort,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 9, fontWeight: FontWeight.w700, color: appMuted(c))),
              const SizedBox(height: 3),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _quality == null ? OS.all : qualityLabel(_quality!),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c)),
                    ),
                  ),
                  Icon(Icons.expand_more_rounded, size: 16, color: appMuted(c)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _qualityOption(BuildContext c, Object value, String label) {
    final selected = value is _AllQualities ? _quality == null : _quality == value;
    return ListTile(
      dense: true,
      onTap: () => Navigator.of(context).pop<Object>(value),
      leading: Icon(
        selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
        size: 18,
        color: selected ? appEmerald(c) : appMuted(c),
      ),
      title: Text(label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w900 : FontWeight.w600,
            color: appText(c),
          )),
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
          if (_from != null || _to != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: OwnerChip(label: OS.clearDates, active: false, onTap: _clearDates),
            ),
        ],
      ),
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
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            MoroccanPlateBadge(
              plate: j.plateNo,
              vehicle: j.vehicle,
              digits: j.plateDigits,
              letters: j.plateLetters,
              prefecture: j.platePrefecture,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _iconLine(c, Icons.calendar_month_rounded, j.date),
                  const SizedBox(height: 3),
                  _iconLine(c, Icons.person_rounded, j.customerName, bold: true),
                  if (j.cin.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    _iconLine(c, Icons.badge_rounded, j.cin),
                  ],
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: kGoldSoft.withValues(alpha: nightOf(c) ? 0.16 : 0.55),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: kGold.withValues(alpha: 0.45)),
                    ),
                    child: Text(
                      '${OS.qualityShort}: ${qualityLabel(j.quality)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: nightOf(c) ? kGoldLight : const Color(0xFF7A5A12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Icon(
                        j.vehicle == PlateVehicle.motorcycle
                            ? Icons.two_wheeler_rounded
                            : Icons.directions_car_filled_rounded,
                        size: 11,
                        color: appMuted(c),
                      ),
                      Text(
                        vehicleLabel(j.vehicle),
                        style: TextStyle(
                            fontSize: 9, fontWeight: FontWeight.w800, color: appMuted(c)),
                      ),
                      if (j.cage != PlateCage.none) ...<Widget>[
                        Icon(Icons.shield_outlined, size: 11, color: appMuted(c)),
                        Text(
                          'كاج',
                          style: TextStyle(
                              fontSize: 9, fontWeight: FontWeight.w800, color: appMuted(c)),
                        ),
                      ],
                      if (j.installation) ...<Widget>[
                        Icon(Icons.handyman_rounded, size: 11, color: appMuted(c)),
                        Text(
                          'تركيب',
                          style: TextStyle(
                              fontSize: 9, fontWeight: FontWeight.w800, color: appMuted(c)),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 96),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: statusColor,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        statusLabel(j.status),
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          // في الوضع الداكن الشارة فاتحة ⇒ النص داكن لتباين واضح.
                          color: nightOf(c) ? const Color(0xFF07130E) : kWhite,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      fmtMoney(j.total),
                      maxLines: 1,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w900, color: appText(c)),
                    ),
                  ),
                  if (j.status != PlatePayStatus.paid) ...<Widget>[
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        '(${fmtNumber(j.paid)} + ${fmtNumber(j.remaining)})',
                        maxLines: 1,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                            fontSize: 10, fontWeight: FontWeight.w700, color: appMuted(c)),
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Icon(Icons.chevron_left_rounded, size: 20, color: appMuted(c)),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _iconLine(BuildContext c, IconData icon, String text, {bool bold = false}) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 12.5, color: appMuted(c)),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w600,
              color: bold ? appText(c) : appMuted(c),
            ),
          ),
        ),
      ],
    );
  }
}

/// علامة خيار «كل الجودات» في قائمة الفلترة (null يعني لا فلترة).
class _AllQualities {
  const _AllQualities();
}

/// ورقة إحصاءات اليوم/الشهر/السنة.
class _PlateStatsSheet extends StatefulWidget {
  final PlatesRepository repo;
  const _PlateStatsSheet({required this.repo});

  @override
  State<_PlateStatsSheet> createState() => _PlateStatsSheetState();
}

class _PlateStatsSheetState extends State<_PlateStatsSheet> {
  String _scope = 'month';
  PlateStats _stats = PlateStats.empty;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (String?, String?) get _range {
    final now = DateTime.now();
    switch (_scope) {
      case 'day':
        return (isoDate(now), isoDate(now));
      case 'year':
        return (isoDate(DateTime(now.year, 1, 1)), isoDate(DateTime(now.year, 12, 31)));
      default:
        return (isoDate(DateTime(now.year, now.month, 1)), isoDate(now));
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final range = _range;
    try {
      final stats = await widget.repo.stats(from: range.$1, to: range.$2);
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    return OwnerSheet(
      title: OS.statsTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              OwnerChip(
                label: OS.today,
                active: _scope == 'day',
                onTap: () {
                  setState(() => _scope = 'day');
                  _load();
                },
              ),
              const SizedBox(width: 6),
              OwnerChip(
                label: OS.thisMonth,
                active: _scope == 'month',
                onTap: () {
                  setState(() => _scope = 'month');
                  _load();
                },
              ),
              const SizedBox(width: 6),
              OwnerChip(
                label: OS.thisYear,
                active: _scope == 'year',
                onTap: () {
                  setState(() => _scope = 'year');
                  _load();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...<Widget>[
            OwnerStatsStrip(
              items: <OwnerStatItem>[
                OwnerStatItem(
                    icon: Icons.directions_car_filled_rounded,
                    value: '${_stats.count}',
                    label: OS.count,
                    color: appEmerald(c)),
                OwnerStatItem(
                    icon: Icons.monetization_on_rounded,
                    value: fmtMoney(_stats.totalSales),
                    label: OS.totalAll,
                    color: appGold(c)),
                OwnerStatItem(
                    icon: Icons.handshake_rounded,
                    value: fmtMoney(_stats.totalPaid),
                    label: OS.collected,
                    color: appGood(c)),
                OwnerStatItem(
                    icon: Icons.schedule_rounded,
                    value: fmtMoney(_stats.totalRemaining),
                    label: OS.outstanding,
                    color: appBad(c)),
              ],
            ),
            const SizedBox(height: 10),
            OwnerSummaryBar(
              text: '${OS.statsScope}: ${_scope == 'day' ? OS.today : (_scope == 'year' ? OS.thisYear : OS.thisMonth)}',
              icon: Icons.insights_rounded,
            ),
          ],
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

String vehicleLabel(PlateVehicle v) => switch (v) {
      PlateVehicle.car => ot('سيارة', 'Voiture'),
      PlateVehicle.motorcycle => ot('دراجة نارية', 'Moto'),
    };

String cageLabel(PlateCage g) => switch (g) {
      PlateCage.none => ot('بدون كاج', 'Sans cage'),
      PlateCage.carNormal => ot('كاج عادي للسيارة', 'Cage voiture'),
      PlateCage.motorcycleNormal => ot('كاج عادي للدراجة النارية', 'Cage moto'),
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
  late final TextEditingController _digits;
  late final TextEditingController _letters;
  late final TextEditingController _prefecture;
  late final TextEditingController _total;
  late final TextEditingController _paid;
  late final TextEditingController _notes;
  late PlateQuality _quality;
  late PlateVehicle _vehicle;
  late PlateCage _cage;
  bool _installation = false;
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
    _digits = TextEditingController(text: j?.plateDigits ?? '');
    _letters = TextEditingController(text: j?.plateLetters ?? '');
    _prefecture = TextEditingController(text: j?.platePrefecture ?? '');
    _total = TextEditingController(text: j == null ? '' : j.total.toStringAsFixed(2));
    _paid = TextEditingController(text: j == null ? '' : j.paid.toStringAsFixed(2));
    _notes = TextEditingController(text: j?.notes ?? '');
    _quality = j?.quality ?? PlateQuality.frenchLayer;
    _vehicle = j?.vehicle ?? PlateVehicle.car;
    _cage = j?.cage ?? PlateCage.none;
    _installation = j?.installation ?? false;
    _date = j == null ? DateTime.now() : parseIso(j.date);
  }

  @override
  void dispose() {
    _name.dispose();
    _cin.dispose();
    _plate.dispose();
    _digits.dispose();
    _letters.dispose();
    _prefecture.dispose();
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
        vehicle: _vehicle,
        plateDigits: _digits.text.trim(),
        plateLetters: _letters.text.trim(),
        platePrefecture: _prefecture.text.trim(),
        cage: _cage,
        installation: _installation,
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

  Widget _choice(
    BuildContext c, {
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? appGold(c) : appBorder(c)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(icon, size: 16, color: active ? kGoldLight : appMuted(c)),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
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
            const SizedBox(height: 12),
            ownerLabel(c, ot('نوع المركبة', 'Type de véhicule')),
            Row(
              children: <Widget>[
                Expanded(
                  child: _choice(
                    c,
                    label: ot('سيارة', 'Voiture'),
                    icon: Icons.directions_car_filled_rounded,
                    active: _vehicle == PlateVehicle.car,
                    onTap: () => setState(() {
                      _vehicle = PlateVehicle.car;
                      // الكاج المقترح لنوع آخر يُعاد إلى «بدون».
                      if (!PlateCage.forVehicle(_vehicle).contains(_cage)) {
                        _cage = PlateCage.none;
                      }
                    }),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _choice(
                    c,
                    label: ot('دراجة نارية', 'Moto'),
                    icon: Icons.two_wheeler_rounded,
                    active: _vehicle == PlateVehicle.motorcycle,
                    onTap: () => setState(() {
                      _vehicle = PlateVehicle.motorcycle;
                      if (!PlateCage.forVehicle(_vehicle).contains(_cage)) {
                        _cage = PlateCage.none;
                      }
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // معاينة حيّة لشكل اللوحة تتغيّر حسب نوع المركبة والأرقام.
            Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: appSurfaceHigh(c),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: appBorder(c)),
              ),
              child: Column(
                children: <Widget>[
                  Text(
                    ot('معاينة اللوحة', 'Aperçu de la plaque'),
                    style: TextStyle(
                        fontSize: 10.5, fontWeight: FontWeight.w800, color: appMuted(c)),
                  ),
                  const SizedBox(height: 8),
                  MoroccanPlateBadge(
                    plate: PlateJobDraft(
                      date: isoDate(_date),
                      customerName: '',
                      cin: '',
                      plateNo: _plate.text,
                      quality: _quality,
                      total: 0,
                      paid: 0,
                      plateDigits: _digits.text,
                      plateLetters: _letters.text,
                      platePrefecture: _prefecture.text,
                    ).composedPlateNo,
                    vehicle: _vehicle,
                    digits: _digits.text,
                    letters: _letters.text,
                    prefecture: _prefecture.text,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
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
                    validator: (v) {
                      if ((v ?? '').trim().isEmpty && _plate.text.trim().isEmpty) {
                        return OS.requiredField;
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: TextFormField(
                    controller: _letters,
                    textDirection: TextDirection.ltr,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: ot('الحروف', 'Lettres'),
                      hintText: 'أ ب ج',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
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
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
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
                    decoration: InputDecoration(
                      labelText: ot('نص اللوحة (اختياري)', 'Texte de la plaque'),
                      isDense: true,
                    ),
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
            InputDecorator(
              decoration: InputDecoration(labelText: ot('الكاج', 'Cage'), isDense: true),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<PlateCage>(
                  value: _cage,
                  isExpanded: true,
                  isDense: true,
                  items: [
                    for (final g in PlateCage.forVehicle(_vehicle))
                      DropdownMenuItem(
                        value: g,
                        child: Text(cageLabel(g),
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      ),
                  ],
                  onChanged: (v) => setState(() => _cage = v ?? PlateCage.none),
                ),
              ),
            ),
            const SizedBox(height: 6),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _installation,
              activeColor: kEmerald,
              title: Text(
                ot('خدمة التركيب', 'Service de pose'),
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: appText(c)),
              ),
              onChanged: (v) => setState(() => _installation = v),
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
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: appMuted(ctx))),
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
                            color: method == m
                                ? appEmerald(ctx)
                                : appSurface(ctx),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                                color: method == m ? appGold(ctx) : appBorder(ctx)),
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
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ot('إلغاء', 'Annuler'))),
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
              Expanded(child: _kv(c, ot('نوع المركبة', 'Véhicule'), vehicleLabel(_job.vehicle))),
              Expanded(child: _kv(c, ot('الكاج', 'Cage'), cageLabel(_job.cage))),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _kv(
                  c,
                  ot('خدمة التركيب', 'Service de pose'),
                  _job.installation ? ot('نعم', 'Oui') : ot('لا', 'Non'),
                ),
              ),
              Expanded(child: _kv(c, ot('الحروف', 'Lettres'), _job.lettersText.isEmpty ? '—' : _job.lettersText)),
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
