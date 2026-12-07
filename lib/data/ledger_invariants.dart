/// ثوابت الدفتر المالي — مراجعة ومصالحة، لا حساب ولا كتابة صامتة.
///
/// المبدأ: `transfers.kind = 'shop_to_home'` **ليس واقعة مالية مستقلة**، بل مرآة
/// لـ`shop_days.daily_profit`. المصدر هو `shop_days`، والمرآة تُشتق منه.
///
/// قواعد السلامة المالية المطبَّقة هنا:
/// 1. الفحص (`auditShopToHome`) **لا يكتب شيئاً** أبداً — تقرير فقط.
/// 2. التعديل يحتاج استدعاءً صريحاً (`applyShopToHome`) مع سبب مكتوب.
/// 3. **لا حذف تلقائي لصفوف متشابهة**: تساوي المبلغ والتاريخ لا يثبت أنها نفس
///    العملية الأصلية. الحذف مشروط بإثبات هوية عملية مشتركة (`op_id`)، وهو غير
///    متاح في المخطط الحالي ⇒ الحذف ممنوع عملياً ويُبلَّغ عنه للمراجعة.
/// 4. **لا حذف صف يتيم ولا تعديل مبلغ مخالف** — يُبلَّغ فقط، فلا يُفقد سجل مالي.
/// 5. كل تعديل يُقيَّد في `_history` قبل تنفيذه، ويمكن التراجع عنه بـ`undoReconcile`.
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// حالة صف المرآة لتاريخ واحد مقابل مصدره.
enum ShopToHomeState {
  /// صف واحد ومطابق للمصدر — لا إجراء.
  ok,

  /// المصدر له مبلغ غير صفري ولا يوجد صف مرآة ⇒ مبلغ المحل غائب عن رصيد البيت.
  missing,

  /// أكثر من صف لنفس التاريخ ⇒ احتساب مزدوج محتمل.
  suspectedDuplicate,

  /// صف واحد لكن المبلغ يخالف المصدر — قد يكون تعديلاً يدوياً مشروعاً.
  mismatch,

  /// صف مرآة بلا `shop_days` أصلاً.
  orphan,
}

/// بند واحد في تقرير المراجعة — يوضح التاريخ والمبالغ والرصيد قبل وبعد المقترح.
class ShopToHomeIssue {
  final String date;
  final ShopToHomeState state;

  /// مبلغ المصدر (`shop_days.daily_profit`)، أو null للصف اليتيم.
  final double? sourceProfit;

  /// مبالغ صفوف المرآة الموجودة فعلاً.
  final List<double> mirrorAmounts;

  /// مجموع ما يراه رصيد البيت الآن من هذا التاريخ.
  final double balanceBefore;

  /// الرصيد الذي سيراه لو طُبّق المقترح. يساوي `balanceBefore` حيث لا مقترح.
  final double balanceAfter;

  /// هل يصلح إصلاحاً آلياً غير هدّام (إدراج صف ناقص فقط).
  final bool autoFixable;

  /// هل يثبت أن الصفوف المتشابهة هي نفس العملية الأصلية (مفتاح عملية مشترك).
  final bool deletionProven;

  /// سبب المنع عند وجوده — يُعرض للمستخدم كما هو.
  final String? blockReason;

  const ShopToHomeIssue({
    required this.date,
    required this.state,
    required this.sourceProfit,
    required this.mirrorAmounts,
    required this.balanceBefore,
    required this.balanceAfter,
    this.autoFixable = false,
    this.deletionProven = false,
    this.blockReason,
  });

  int get mirrorRows => mirrorAmounts.length;

  @override
  String toString() => 'ShopToHomeIssue($date, $state, source=$sourceProfit, '
      'mirror=$mirrorAmounts, before=$balanceBefore, after=$balanceAfter)';
}

/// تقرير المراجعة الكامل.
class ShopToHomeReport {
  final List<ShopToHomeIssue> issues;

  const ShopToHomeReport(this.issues);

  const ShopToHomeReport.clean() : issues = const <ShopToHomeIssue>[];

  bool get isClean => issues.isEmpty;

  /// ما يمكن إصلاحه آلياً بلا حذف ولا تعديل (إدراج صف ناقص).
  List<ShopToHomeIssue> get autoFixable =>
      issues.where((i) => i.autoFixable).toList(growable: false);

  /// ما يحتاج قراراً بشرياً.
  List<ShopToHomeIssue> get needsReview =>
      issues.where((i) => !i.autoFixable).toList(growable: false);
}

/// نتيجة التطبيق — ما نُفّذ فعلاً وما تُرك للمراجعة.
class ShopToHomeApplyResult {
  final List<String> insertedDates;
  final List<String> skippedDates;
  final List<int> journalIds;

  const ShopToHomeApplyResult({
    required this.insertedDates,
    required this.skippedDates,
    required this.journalIds,
  });

  bool get changedAnything => insertedDates.isNotEmpty;
}

class LedgerInvariants {
  const LedgerInvariants();

  static const String shopToHomeKind = 'shop_to_home';

  /// مراجعة **للقراءة فقط** — لا تكتب أي شيء في القاعدة.
  Future<ShopToHomeReport> auditShopToHome(
    DatabaseExecutor db, {
    String? onlyDate,
  }) async {
    final issues = <ShopToHomeIssue>[];

    final days = await db.query(
      'shop_days',
      columns: const <String>['date', 'daily_profit'],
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
        columns: const <String>['id', 'amount', 'note'],
        where: 'kind = ? AND date = ?',
        whereArgs: <Object?>[shopToHomeKind, date],
        orderBy: 'id ASC',
      );
      final amounts = rows
          .map((r) => (r['amount'] as num).toDouble())
          .toList(growable: false);
      final before = amounts.fold<double>(0, (a, b) => a + b);

      if (rows.isEmpty) {
        if (profit == 0) continue;
        issues.add(ShopToHomeIssue(
          date: date,
          state: ShopToHomeState.missing,
          sourceProfit: profit,
          mirrorAmounts: const <double>[],
          balanceBefore: before,
          balanceAfter: profit,
          autoFixable: true,
        ));
        continue;
      }

      if (rows.length > 1) {
        final proven = _provesSameOperation();
        issues.add(ShopToHomeIssue(
          date: date,
          state: ShopToHomeState.suspectedDuplicate,
          sourceProfit: profit,
          mirrorAmounts: amounts,
          balanceBefore: before,
          balanceAfter: proven ? profit : before,
          deletionProven: proven,
          blockReason: proven
              ? null
              : 'صفوف متشابهة بلا هوية عملية مشتركة — الحذف يحتاج قراراً بشرياً',
        ));
        continue;
      }

      final found = amounts.single;
      if (found != profit) {
        issues.add(ShopToHomeIssue(
          date: date,
          state: ShopToHomeState.mismatch,
          sourceProfit: profit,
          mirrorAmounts: amounts,
          balanceBefore: before,
          balanceAfter: before,
          blockReason: 'المبلغ يخالف المصدر — قد يكون تعديلاً يدوياً مشروعاً',
        ));
      }
    }

    // صفوف مرآة يتيمة: لا `shop_days` يقابلها.
    final orphanDates = await db.rawQuery(
      'SELECT date FROM transfers '
      "WHERE kind = ?${onlyDate == null ? '' : ' AND date = ?'} "
      'GROUP BY date ORDER BY date ASC',
      onlyDate == null
          ? <Object?>[shopToHomeKind]
          : <Object?>[shopToHomeKind, onlyDate],
    );
    for (final row in orphanDates) {
      final date = row['date'] as String;
      if (knownDates.contains(date)) continue;
      final mirrorRows = await db.query(
        'transfers',
        columns: const <String>['id', 'amount'],
        where: 'kind = ? AND date = ?',
        whereArgs: <Object?>[shopToHomeKind, date],
        orderBy: 'id ASC',
      );
      final amounts = mirrorRows
          .map((r) => (r['amount'] as num).toDouble())
          .toList(growable: false);
      final total = amounts.fold<double>(0, (a, b) => a + b);
      issues.add(ShopToHomeIssue(
        date: date,
        state: ShopToHomeState.orphan,
        sourceProfit: null,
        mirrorAmounts: amounts,
        balanceBefore: total,
        balanceAfter: total,
        blockReason: 'لا يوجد يوم محل لهذا التحويل — الحذف يُتلف مالاً مسجّلاً',
      ));
    }

    return ShopToHomeReport(issues);
  }

  /// تطبيق الإصلاحات **غير الهدّامة** فقط: إدراج صف مرآة ناقص.
  ///
  /// لا يحذف صفاً ولا يعدّل مبلغاً. كل إدراج يُسبق بتسجيل في `_history`
  /// يحمل الصف الكامل، فيمكن التراجع عنه بـ[undoReconcile].
  ///
  /// [allowDeletion] موجود للمستقبل فقط: لن يُنفّذ حذفاً إلا إذا أثبتت
  /// [ShopToHomeIssue.deletionProven] أن الصفوف نفس العملية الأصلية.
  Future<ShopToHomeApplyResult> applyShopToHome(
    Database db, {
    String? onlyDate,
    required String reason,
    bool allowDeletion = false,
  }) async {
    final inserted = <String>[];
    final skipped = <String>[];
    final journalIds = <int>[];

    await db.transaction((txn) async {
      final report = await auditShopToHome(txn, onlyDate: onlyDate);
      for (final issue in report.issues) {
        if (issue.state == ShopToHomeState.missing && issue.sourceProfit != null) {
          final id = await txn.insert('transfers', <String, Object?>{
            'kind': shopToHomeKind,
            'date': issue.date,
            'amount': issue.sourceProfit,
            'note': null,
            'created_at': DateTime.now().toIso8601String(),
          });
          final journalId = await txn.insert('_history', <String, Object?>{
            'op_id': null,
            'entity': 'transfers',
            'entity_key': issue.date,
            'change': 'reconcile_insert',
            'before_json': null,
            'after_json': jsonEncode(<String, Object?>{
              'table': 'transfers',
              'id': id,
              'kind': shopToHomeKind,
              'date': issue.date,
              'amount': issue.sourceProfit,
            }),
            'hlc': null,
            'device_id': null,
            'created_at': DateTime.now().toIso8601String(),
          });
          journalIds.add(journalId);
          inserted.add(issue.date);
          continue;
        }

        if (issue.state == ShopToHomeState.suspectedDuplicate &&
            allowDeletion &&
            issue.deletionProven) {
          // غير قابل للوصول في المخطط الحالي (لا هوية عملية)، ومقصود:
          // الحذف لا يحدث إلا بإثبات. يُترك هنا ليكون الشرط صريحاً في الكود.
          skipped.add(issue.date);
          continue;
        }

        skipped.add(issue.date);
      }

      await txn.insert('audit_log', <String, Object?>{
        'entity': 'transfers',
        'action': 'reconcile_shop_to_home',
        'details': jsonEncode(<String, Object?>{
          'reason': reason,
          'inserted': inserted,
          'skipped': skipped,
          'at': DateTime.now().toIso8601String(),
        }),
        'created_at': DateTime.now().toIso8601String(),
      });
    });

    return ShopToHomeApplyResult(
      insertedDates: inserted,
      skippedDates: skipped,
      journalIds: journalIds,
    );
  }

  /// تراجع عن إدراجات سابقة — يحذف الصفوف المدرَجة فقط، ولا يمسّ شيئاً آخر.
  Future<int> undoReconcile(Database db, List<int> journalIds) async {
    if (journalIds.isEmpty) return 0;
    var undone = 0;
    await db.transaction((txn) async {
      for (final journalId in journalIds) {
        final rows = await txn.query(
          '_history',
          columns: const <String>['id', 'after_json', 'change'],
          where: 'id = ?',
          whereArgs: <Object?>[journalId],
        );
        if (rows.isEmpty) continue;
        final change = rows.first['change'] as String?;
        if (change != 'reconcile_insert') continue;
        final raw = rows.first['after_json'] as String?;
        if (raw == null) continue;
        final data = jsonDecode(raw) as Map<String, Object?>;
        if (data['table'] != 'transfers') continue;
        final deleted = await txn.delete(
          'transfers',
          where: 'id = ?',
          whereArgs: <Object?>[data['id']],
        );
        if (deleted == 0) continue;
        undone++;
        await txn.update(
          '_history',
          <String, Object?>{'change': 'reconcile_undone'},
          where: 'id = ?',
          whereArgs: <Object?>[journalId],
        );
      }
    });
    return undone;
  }

  /// هل يمكن إثبات أن الصفوف المتشابهة هي نفس العملية الأصلية؟
  ///
  /// لا يوجد في المخطط الحالي أي عمود يحمل هوية العملية (`op_id`) على
  /// `transfers`، وتساوي المبلغ والتاريخ **ليس إثباتاً**: صفّان بمبلغ متساوٍ قد
  /// يكونان عمليتين حقيقيتين. لذلك الجواب `false` دائماً، والحذف التلقائي ممنوع
  /// بحكم التصميم. حين يُضاف `op_id` فعلاً، تُستبدل هذه الدالة بفحص حقيقي.
  bool _provesSameOperation() => false;
}
