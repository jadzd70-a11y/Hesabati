import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/owner_accounting.dart';
import '../design/adaptive.dart';
import 'owner_widgets.dart';

/// بطاقة «ربط الترقيم والسلع بالحسابات» داخل التقارير — للمالك فقط.
///
/// تعرض ما قُبض فعلاً (دخل كاش)، وما بقي ذمماً (ليس دخلاً)، وتكلفة البضاعة
/// المباعة وربح المبيعات، وقيمة المخزون كأصل. لا تُضاف هذه المبالغ إلى ربح
/// المحل مرة ثانية: المقبوض يدخل الصندوق ويظهر في لاكيس اليوم أساساً.
class OwnerAccountingCard extends StatelessWidget {
  final DatabaseService service;
  final String ownerUid;
  final String from;
  final String to;

  const OwnerAccountingCard({
    super.key,
    required this.service,
    required this.ownerUid,
    required this.from,
    required this.to,
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.link_rounded, size: 18, color: appGold(c)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'الترقيم والسلع في الحسابات',
                  style: TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w900, color: appText(c)),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: appGold(c).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'بلا احتساب مزدوج',
                  style: TextStyle(
                      fontSize: 9.5, fontWeight: FontWeight.w900, color: appGold(c)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          FutureBuilder<OwnerAccountingSnapshot>(
            future: OwnerAccounting(service, ownerUid: ownerUid).snapshot(from: from, to: to),
            builder: (context, snap) {
              if (!snap.hasData) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: appGold(c)),
                    ),
                  ),
                );
              }
              final s = snap.data!;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _row(c, 'تحصيلات الترقيم (دخل كاش)', s.plateCollected, tone: appGood(c)),
                  _row(c, 'ذمم الترقيم (ليست دخلاً)', s.plateOutstanding, tone: appBad(c)),
                  _row(c, 'قيمة أعمال الترقيم', s.plateContractValue),
                  const SizedBox(height: 6),
                  Divider(height: 1, color: appBorder(c)),
                  const SizedBox(height: 6),
                  _row(c, 'مبيعات السلع', s.goodsSales),
                  _row(c, 'المحصّل من السلع (دخل كاش)', s.goodsSalesReceived, tone: appGood(c)),
                  _row(c, 'ذمم السلع (ليست دخلاً)', s.goodsReceivable, tone: appBad(c)),
                  _row(c, 'تكلفة البضاعة المباعة', s.goodsCogs),
                  _row(c, 'ربح المبيعات', s.goodsProfit,
                      tone: s.goodsProfit < 0 ? appBad(c) : appGood(c)),
                  const SizedBox(height: 6),
                  Divider(height: 1, color: appBorder(c)),
                  const SizedBox(height: 6),
                  _row(c, 'توريد المخزون (أصل لا مصروف)', s.goodsPurchases),
                  _row(c, 'قيمة المخزون الحالية (تكلفة)', s.stockValue),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: appGold(c).withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: appGold(c).withValues(alpha: 0.30)),
                    ),
                    child: Text(
                      'القاعدة: المقبوض من الترقيم والسلع يدخل الصندوق ويُحسب مرة واحدة '
                      'ضمن كاش/لاكي المحل؛ المتبقي ذمم على الزبائن لا دخل؛ ومشتريات المخزون '
                      'تحويل كاش إلى بضاعة فلا تُحسب مصروفاً ثانياً.',
                      style: TextStyle(
                          fontSize: 10.5,
                          height: 1.5,
                          fontWeight: FontWeight.w700,
                          color: appText(c)),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext c, String label, double value, {Color? tone}) {
    final color = tone ?? appText(c);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: appMuted(c)),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            ownerLtr(fmtMoney(value)),
            maxLines: 1,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: color),
          ),
        ],
      ),
    );
  }
}
