/// ثوابت الدفتر المالي — تُستخدم للمصالحة والتحقق، ولا تغيّر أي حساب قائم.
///
/// المبدأ: `transfers.kind = 'shop_to_home'` **ليس واقعة مالية مستقلة**، بل مرآة
/// لـ`shop_days.daily_profit`. المصدر هو `shop_days`، والمرآة تُشتق منه.
/// إذا انحرف الاثنان فالرصيد يخطئ أو يُحتسب مرتين.
library;

import 'package:sqflite/sqflite.dart';

/// حالة صف المرآة لتاريخ واحد مقابل مصدره.
enum ShopToHomeState {
  /// صف واحد ومطابق للمصدر — لا إجراء.
  ok,

  /// المصدر له مبلغ غير صفري ولا يوجد صف مرآة — أُدرج الآن.
  missing,

  /// أكثر من صف لنفس التاريخ ⇒ احتساب مزدوج — حُذف الزائد.
  duplicate,

  /// صف واحد لكن المبلغ يخالف المصدر — **يُبلَّغ فقط ولا يُعدَّل**.
  mismatch,

  /// صف مرآة بلا `shop_days` أصلاً — **يُبلَّغ فقط ولا يُحذف** (حذفه يُتلف مالاً).
  orphan,
}

/// إجراء واحد نفّذه أو رصده التوفيق.
class ShopToHomeFix {
  final String date;
  final ShopToHomeState state;

  /// مبلغ المصدر (`shop_days.daily_profit`).
  final double? profit;

  /// المبلغ الموجود فعلاً في المرآة.
  final double? found;

  /// عدد الصفوف المحذوفة.
  final int removed;

  /// هل أُدرج صف جديد.
  final bool inserted;

  const ShopToHomeFix({
    required this.date,
    required this.state,
    this.profit,
    this.found,
    this.removed = 0,
    this.inserted = false,
  });

  @override
  String toString() =>
      'ShopToHomeFix($date, $state, profit=$profit, found=$found, '
      'removed=$removed, inserted=$inserted)';
}

/// نتيجة التوفيق.
class ReconcileReport {
  /// ما تغيّر فعلياً في القاعدة.
  final List<ShopToHomeFix> repaired;

  /// ما رُصد ولم يُصلَح (مخالفة مبلغ، أو صف يتيم).
  final List<ShopToHomeFix> flagged;

  const ReconcileReport({required this.repaired, required this.flagged});

  const ReconcileReport.clean()
      : repaired = const <ShopToHomeFix>[],
        flagged = const <ShopToHomeFix>[];

  bool get isClean => repaired.isEmpty && flagged.isEmpty;
  bool get hasFlagged => flagged.isNotEmpty;
  int get repairedCount => repaired.length;
}

/// توفيق مرآة «محل ← بيت» — عملية نقية لا تعرف الشبكة ولا الواجهة.
///
/// لا تكتب في `audit_log`: المستدعي مسؤول عن تسجيل الأثر، لأن هذا الملف
/// يُستدعى من الفتح والاسترجاع والمزامنة بسياقات مختلفة.
class LedgerInvariants {
  const LedgerInvariants();

  /// نوع التحويل الذي يمثّل المرآة.
  static const String shopToHomeKind = 'shop_to_home';

  /// يوفّق صفوف المرآة مع `shop_days`.
  ///
  /// [onlyDate] يقصر العمل على تاريخ واحد (يُستخدم بعد مزامنة يوم واحد).
  ///
  /// سياسة التغيير — محافظة بقصد:
  /// - يُنشئ صفاً ناقصاً (وإلا ضاع مبلغ المحل من رصيد البيت).
  /// - يحذف الصفوف الزائدة (وإلا احتُسب المبلغ مرتين).
  /// - **لا يعدّل مبلغ صف قائم أبداً**، لأن الفرق قد يكون تعديلاً يدوياً مشروعاً
  ///   ⇒ يُبلَّغ عنه ليقرّر المستخدم.
  /// - **لا يحذف صفاً يتيماً**، لأن حذفه يُتلف مالاً مسجّلاً.
  ///
  /// العلمية: تشغيلها مرتين متتاليتين يعطي نتيجة نظيفة في الثانية.
  Future<ReconcileReport> reconcileShopToHome(
    DatabaseExecutor db, {
    String? onlyDate,
  }) async {
    final repaired = <ShopToHomeFix>[];
    final flagged = <ShopToHomeFix>[];

    final days = await db.query(
      'shop_days',
      columns: ['date', 'daily_profit'],
      where: onlyDate == null ? null : 'date = ?',
      whereArgs: onlyDate == null ? null : <Object?>[onlyDate],
      orderBy: 'date ASC',
    );

    final knownDates = <String>{};

    for (final day in days) {
      final date = day['date'] as String;
      knownDates.add(date);
      final profit = (day['daily_profit'] as num).toDouble();

      final rows = await db.query(
        'transfers',
        columns: ['id', 'amount'],
        where: 'kind = ? AND date = ?',
        whereArgs: <Object?>[shopToHomeKind, date],
        orderBy: 'id ASC',
      );

      if (rows.isEmpty) {
        if (profit == 0) continue;
        await db.insert('transfers', <String, Object?>{
          'kind': shopToHomeKind,
          'date': date,
          'amount': profit,
          'note': null,
          'created_at': DateTime.now().toIso8601String(),
        });
        repaired.add(ShopToHomeFix(
          date: date,
          state: ShopToHomeState.missing,
          profit: profit,
          inserted: true,
        ));
        continue;
      }

      if (rows.length > 1) {
        final keepId = _pickKeeper(rows, profit);
        var removed = 0;
        for (final row in rows) {
          final id = (row['id'] as num).toInt();
          if (id == keepId) continue;
          await db.delete('transfers', where: 'id = ?', whereArgs: <Object?>[id]);
          removed++;
        }
        repaired.add(ShopToHomeFix(
          date: date,
          state: ShopToHomeState.duplicate,
          profit: profit,
          removed: removed,
        ));
        continue;
      }

      final found = (rows.first['amount'] as num).toDouble();
      if (found != profit) {
        flagged.add(ShopToHomeFix(
          date: date,
          state: ShopToHomeState.mismatch,
          profit: profit,
          found: found,
        ));
      }
    }

    // صفوف مرآة يتيمة: لا `shop_days` يقابلها.
    final mirrorRows = await db.rawQuery(
      'SELECT date, COUNT(*) AS n FROM transfers WHERE kind = ? '
      '${onlyDate == null ? '' : 'AND date = ? '}'
      'GROUP BY date ORDER BY date ASC',
      onlyDate == null
          ? <Object?>[shopToHomeKind]
          : <Object?>[shopToHomeKind, onlyDate],
    );
    for (final row in mirrorRows) {
      final date = row['date'] as String;
      if (knownDates.contains(date)) continue;
      flagged.add(ShopToHomeFix(
        date: date,
        state: ShopToHomeState.orphan,
        removed: 0,
      ));
    }

    return ReconcileReport(repaired: repaired, flagged: flagged);
  }

  /// يفضّل الصف المطابق للمصدر، وإلا الأقدم (`id` الأصغر) — `rows` مرتّبة تصاعدياً.
  int _pickKeeper(List<Map<String, Object?>> rows, double profit) {
    for (final row in rows) {
      if ((row['amount'] as num).toDouble() == profit) {
        return (row['id'] as num).toInt();
      }
    }
    return (rows.first['id'] as num).toInt();
  }
}
