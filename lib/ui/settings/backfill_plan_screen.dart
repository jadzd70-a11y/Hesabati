import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/app_database.dart';
import '../../sync/backfill.dart';

/// «تقرير الترحيل» — عرض **قراءة فقط** لخطة Backfill: كم صفاً سيُرفع من كل
/// مصدر، وكم يُتخطّى، والمشتق المستثنى، والتعارضات.
///
/// لا يكتب هذا التقرير شيئاً: لا `uuid`، ولا `_ops`، ولا `_sync_state`.
/// ولا يرفع شيئاً إلى السحابة.
class BackfillPlanScreen extends StatefulWidget {
  const BackfillPlanScreen({super.key, required this.service});

  final DatabaseService service;

  @override
  State<BackfillPlanScreen> createState() => _BackfillPlanScreenState();
}

class _BackfillPlanScreenState extends State<BackfillPlanScreen> {
  BackfillPlan? _plan;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final db = await widget.service.database;
      final plan = await const LedgerBackfill().planReport(db);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذّر بناء التقرير: $e';
        _loading = false;
      });
    }
  }

  Future<void> _copy() async {
    final plan = _plan;
    if (plan == null) return;
    await Clipboard.setData(ClipboardData(text: plan.toText()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('نُسخ التقرير — الصقه للمراجعة')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(
        title: const Text('تقرير الترحيل (قراءة فقط)'),
        actions: <Widget>[
          IconButton(
            onPressed: _loading || plan == null ? null : _copy,
            icon: const Icon(Icons.copy_all_rounded),
            tooltip: 'نسخ التقرير',
          ),
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
            tooltip: 'تحديث',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                if (_error != null)
                  Card(
                    color: theme.colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_error!),
                    ),
                  ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(Icons.visibility_outlined,
                                color: theme.colorScheme.primary),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'قراءة فقط — لا رفع ولا تعديل',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'هذا التقرير يعدّ الصفوف القديمة التي لا سجل مزامنة لها '
                          'ويُظهر ما سيرفعه الترحيل بعد موافقتك، مع مفتاح كل صف '
                          'وسبب إدراجه. لا يكتب شيئاً ولا يعرض أي مبلغ.',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                if (plan != null && plan.alreadyDone)
                  Card(
                    color: theme.colorScheme.secondaryContainer,
                    child: const Padding(
                      padding: EdgeInsets.all(14),
                      child: Text(
                        'نُفِّذت تعبئة سابقة على هذه القاعدة ⇒ لا شيء سيُرفع.',
                      ),
                    ),
                  ),
                if (plan != null && !plan.alreadyDone) ...<Widget>[
                  _numbersCard(theme, plan),
                  const SizedBox(height: 12),
                  Text('حسب النوع', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ..._sourceCards(theme, plan),
                  if (plan.uploadItems.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Text('الصفوف التي ستُرفع (بمفاتيحها)',
                        style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    _itemsCard(theme, plan.uploadItems),
                  ],
                  if (plan.skippedItems.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Text('عيّنة من المتخطّى وأسبابها',
                        style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    _itemsCard(theme, plan.skippedItems),
                  ],
                  const SizedBox(height: 12),
                  Text('استثناءات وحراسة', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  _guardsCard(theme, plan),
                ],
              ],
            ),
    );
  }

  Widget _numbersCard(ThemeData theme, BackfillPlan plan) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _kv('عمليات جديدة ستُرفع', '${plan.totalToUpload}'),
            _kv('صفوف متخطّاة (لها سجل سابق)', '${plan.totalSkipped}'),
            _kv('صفوف مفحوصة', '${plan.totalScanned}'),
            const Divider(),
            _kv('تعارضات موقوفة', '${plan.conflicts}'),
            _kv('عمليات معلّقة غير مرفوعة', '${plan.pendingOps}'),
          ],
        ),
      ),
    );
  }

  List<Widget> _sourceCards(ThemeData theme, BackfillPlan plan) {
    final keys = <String>{
      ...plan.upload.keys,
      ...plan.skipped.keys,
      ...plan.scanned.keys,
    }.toList()
      ..sort();
    if (keys.isEmpty) {
      return <Widget>[
        Card(
          child: const ListTile(
            leading: Icon(Icons.inbox_outlined),
            title: Text('لا صفوف قديمة في أي مصدر'),
            subtitle: Text('كل ما في هذه القاعدة له سجل مزامنة بالفعل.'),
          ),
        ),
      ];
    }
    return <Widget>[
      for (final k in keys)
        Card(
          child: ListTile(
            title: Text(LedgerBackfill.tableLabels[k] ?? k),
            subtitle: Text(
              'سيُرفع ${plan.upload[k] ?? 0} · متخطّى ${plan.skipped[k] ?? 0}'
              ' · مفحوص ${plan.scanned[k] ?? 0}\n$k',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ),
    ];
  }

  Widget _itemsCard(ThemeData theme, List<BackfillItem> items) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final i in items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${i.label} · ${i.opType}'
                      '${i.financial ? ' · مالي' : ' · غير مالي'}',
                    ),
                    Text(
                      i.entityKey,
                      style: theme.textTheme.bodySmall,
                      textDirection: TextDirection.ltr,
                    ),
                    Text(i.reason, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _guardsCard(ThemeData theme, BackfillPlan plan) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _kv('تحويلات مشتقة مستثناة (shop_to_home)',
                '${plan.derivedSkipped}'),
            _kv('أحداث خارج السقف (${plan.auditLimit})', '${plan.auditBeyondLimit}'),
            _kv('تصادم معرّفات (يجب 0)', '${plan.opIdCollisions}'),
            if (plan.conflictEntities.isNotEmpty)
              _kv('كيانات عليها تعارض', plan.conflictEntities.join(', ')),
            const SizedBox(height: 8),
            Text(
              'المشتق لا يُرفع لأنه يُبنى محلياً من كاش اليوم. أي صف له سجل '
              'سابق يُتخطّى حتى لا يتكرر — ويُبقى ما في السحابة كما هو.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
