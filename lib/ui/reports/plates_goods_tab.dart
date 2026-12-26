import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../data/app_database.dart';
import '../../data/goods_repository.dart';
import '../../data/plate_ledger_link.dart';
import '../../data/plates_repository.dart';
import '../design/adaptive.dart';
import '../owner/owner_widgets.dart';
import '../widgets.dart';

/// تقرير الترقيم والسلع داخل صفحة التقارير: مداخيل العمليات، عدد لوحات
/// السيارات/الدراجات، المقبوض والمتبقي، تكلفة المواد المستهلكة، وقيمة المخزون.
class PlatesGoodsReportTab extends StatefulWidget {
  final DatabaseService service;
  final String? ownerUid;
  final String from;
  final String to;
  final String periodLabel;

  const PlatesGoodsReportTab({
    super.key,
    required this.service,
    required this.ownerUid,
    required this.from,
    required this.to,
    required this.periodLabel,
  });

  @override
  State<PlatesGoodsReportTab> createState() => PlatesGoodsReportTabState();
}

class PlatesGoodsReportTabState extends State<PlatesGoodsReportTab> {
  final _search = TextEditingController();
  PlateVehicle? _vehicle;
  List<PlateJob> _jobs = const <PlateJob>[];
  List<PlateMaterialUsage> _usage = const <PlateMaterialUsage>[];
  GoodsStats _goodsStats = GoodsStats.empty;
  bool _loading = true;
  String? _error;
  int _seq = 0;

  bool get _allowed => widget.ownerUid != null && widget.ownerUid!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PlatesGoodsReportTab old) {
    super.didUpdateWidget(old);
    if (old.from != widget.from || old.to != widget.to || old.ownerUid != widget.ownerUid) {
      _load();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> reload() => _load();

  Future<void> _load() async {
    if (!_allowed) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final seq = ++_seq;
    try {
      final plates = PlatesRepository(widget.service, ownerUid: widget.ownerUid);
      final goods = GoodsRepository(widget.service, ownerUid: widget.ownerUid);
      final jobs = await plates.list(
        from: widget.from,
        to: widget.to,
        query: _search.text,
        vehicle: _vehicle,
      );
      final usage = await plates.materialUsage(
        from: widget.from,
        to: widget.to,
        vehicle: _vehicle,
        brand: _search.text,
      );
      final stats = await goods.stats();
      if (!mounted || seq != _seq) return;
      setState(() {
        _jobs = jobs;
        _usage = usage;
        _goodsStats = stats;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context;
    if (!_allowed) {
      return EmptyState(icon: Icons.lock_outline_rounded, message: 'خاصّة بمالك التطبيق');
    }
    final cars = _jobs.where((j) => j.vehicle == PlateVehicle.car).length;
    final motos = _jobs.where((j) => j.vehicle == PlateVehicle.motorcycle).length;
    final total = _jobs.fold<double>(0, (a, j) => a + j.total);
    final paid = _jobs.fold<double>(0, (a, j) => a + j.paid);
    final remaining = _jobs.fold<double>(0, (a, j) => a + j.remaining);
    final cashPaid = _jobs
        .where((j) => !PlateLedgerLink.isBankMethod(j.paymentMethod))
        .fold<double>(0, (a, j) => a + j.paid);
    final bankPaid = _jobs
        .where((j) => PlateLedgerLink.isBankMethod(j.paymentMethod))
        .fold<double>(0, (a, j) => a + j.paid);
    final materialsCost = _jobs.fold<double>(0, (a, j) => a + j.materialsCost);
    final profit = total - materialsCost;
    final consumed = _usage.fold<double>(0, (a, u) => a + u.cost);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          'الفترة: ${widget.periodLabel} · ${widget.from} ← ${widget.to}',
          style: TextStyle(fontSize: 10.5, color: appMuted(c)),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _search,
          onChanged: (_) => _load(),
          decoration: InputDecoration(
            hintText: 'بحث بالماركة أو رقم اللوحة أو الزبون…',
            isDense: true,
            prefixIcon: Icon(Icons.search_rounded, size: 18, color: appMuted(c)),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          children: <Widget>[
            OwnerChip(
              label: 'الكل',
              active: _vehicle == null,
              onTap: () {
                setState(() => _vehicle = null);
                _load();
              },
            ),
            OwnerChip(
              label: 'سيارات',
              active: _vehicle == PlateVehicle.car,
              onTap: () {
                setState(() => _vehicle = PlateVehicle.car);
                _load();
              },
            ),
            OwnerChip(
              label: 'دراجات',
              active: _vehicle == PlateVehicle.motorcycle,
              onTap: () {
                setState(() => _vehicle = PlateVehicle.motorcycle);
                _load();
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null)
          Text(_error!, style: TextStyle(fontSize: 11, color: appBad(c)))
        else ...<Widget>[
          _statCard(
            c,
            title: 'عمليات الترقيم',
            rows: <(String, String)>[
              ('عدد العمليات', '${_jobs.length}'),
              ('سيارات', '$cars'),
              ('دراجات', '$motos'),
              ('الإجمالي', fmtMoney(total)),
              ('المقبوض', fmtMoney(paid)),
              ('مقبوض نقدي (المحل)', fmtMoney(cashPaid)),
              ('مقبوض بنكي (البنك)', fmtMoney(bankPaid)),
              ('المتبقي', fmtMoney(remaining)),
            ],
          ),
          const SizedBox(height: 10),
          _statCard(
            c,
            title: 'المواد والربح',
            rows: <(String, String)>[
              ('تكلفة المواد', fmtMoney(materialsCost)),
              ('المواد المستهلكة', fmtMoney(consumed)),
              ('ربح العمليات', fmtMoney(profit)),
            ],
          ),
          const SizedBox(height: 10),
          _statCard(
            c,
            title: 'المخزون',
            rows: <(String, String)>[
              ('عدد السلع', '${_goodsStats.products}'),
              ('إجمالي الكمية', fmtNumber(_goodsStats.totalQty)),
              ('قيمة المخزون', fmtMoney(_goodsStats.stockValue)),
              ('منخفض', '${_goodsStats.lowStock}'),
              ('نافد', '${_goodsStats.outOfStock}'),
            ],
          ),
          const SizedBox(height: 12),
          SectionHeader(icon: Icons.inventory_2_rounded, title: 'المواد المستهلكة في الترقيم'),
          const SizedBox(height: 6),
          if (_usage.isEmpty)
            Text('لا توجد مواد مستهلكة في هذه الفترة.',
                style: TextStyle(fontSize: 11, color: appMuted(c)))
          else
            for (final u in _usage)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.circle, size: 7, color: appGold(c)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '${u.name} · ${fmtNumber(u.qty)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11.5, fontWeight: FontWeight.w800, color: appText(c)),
                          ),
                          Text(
                            '${u.jobLabel.ifEmpty('—')} · ${u.vehicle == PlateVehicle.car ? 'سيارة' : 'دراجة'}'
                            '${u.brand.isEmpty ? '' : ' · ${u.brand}'} · ${u.date}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 9.5, color: appMuted(c)),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      fmtMoney(u.cost),
                      textDirection: TextDirection.ltr,
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: appEmerald(c)),
                    ),
                  ],
                ),
              ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: appSurfaceHigh(c),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: appBorder(c)),
            ),
            child: Text(
              'ملاحظة محاسبية: المقبوض من كل عملية مُرحَّل مرة واحدة — النقدي إلى صندوق '
              'المحل، والتحويل/الشيك إلى البنك عبر البيت (نقل داخلي لا يُحتسب دخلاً جديداً). '
              'المتبقي مستحقّ لا يدخل الأرصدة، وتكلفة المواد لا تُسجَّل مصروفاً ثانياً '
              '(شراء السلع مسجَّل مرة واحدة)، وتظهر هنا لحساب ربح العملية فقط.',
              style: TextStyle(fontSize: 10, color: appMuted(c), height: 1.5),
            ),
          ),
        ],
      ],
    );
  }

  Widget _statCard(BuildContext c, {required String title, required List<(String, String)> rows}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
              Icon(Icons.insights_rounded, size: 15, color: appGold(c)),
              const SizedBox(width: 6),
              Text(title,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w900, color: appText(c))),
            ],
          ),
          const SizedBox(height: 6),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(r.$1,
                        style: TextStyle(fontSize: 10.5, color: appMuted(c))),
                  ),
                  Text(
                    r.$2,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
