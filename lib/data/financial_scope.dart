/// نطاق الحساب المحلي — **من يملك بيانات الدفتر الموجودة على هذا الجهاز؟**
///
/// المشكلة التي يعالجها هذا الملف:
/// قاعدة SQLite المحلية **واحدة لكل تثبيت**، ولا يوجد في أي جدول مالي عمود
/// `user_id`. فإذا أُنشئ حساب سحابي جديد (أو استُعيد حساب) بعد تصفير السحابة،
/// تبقى صفوف الحساب القديم على الجهاز، فتظهر في الحساب الجديد كأنها له —
/// والأخطر أن `_ops` القديمة قد تُرفع إلى الحساب الجديد.
///
/// الحل: مفتاح مالك محلي (`cloud_owner_user_id` في `_sync_state`) + تقرير مصادر
/// (كل جدول: عدد الصفوف والمجموع + قيم الأرصدة الافتتاحية) + تصفير **للبيانات
/// المالية فقط** يحافظ على: الحساب السحابي، الجلسة، المفاتيح، جهاز المزامنة،
/// اللغة، والمظهر.
library;

import 'package:sqflite/sqflite.dart';

/// صف واحد في تقرير المصادر.
class FinancialTableRow {
  final String table;
  final String labelAr;
  final String labelFr;
  final int rows;
  final double? sum;
  const FinancialTableRow({
    required this.table,
    required this.labelAr,
    required this.labelFr,
    required this.rows,
    this.sum,
  });
}

/// تقرير تشخيصي **قراءة فقط**: من أين تأتي الأرقام المعروضة؟
class FinancialAudit {
  /// الجداول المالية (عدا الأرصدة الافتتاحية التي تُعرض مفصّلة).
  final List<FinancialTableRow> tables;

  /// الأرصدة الافتتاحية كما هي مخزّنة: box → amount.
  final List<MapEntry<String, double>> openings;

  /// عمليات محلية لم تُرفع بعد.
  final int pendingOps;

  /// صفوف سجل التغييرات المحلي.
  final int historyRows;

  /// صفوف سجل التدقيق (يُمسح مع التصفير، ولا يدخل في «هل هناك بيانات»).
  final int auditRows;

  /// الحساب السحابي المرتبط محلياً بهذه البيانات (فارغ = غير مربوط بعد).
  final String? ownerUserId;

  const FinancialAudit({
    required this.tables,
    required this.openings,
    required this.pendingOps,
    required this.historyRows,
    required this.auditRows,
    required this.ownerUserId,
  });

  static const FinancialAudit empty = FinancialAudit(
    tables: <FinancialTableRow>[],
    openings: <MapEntry<String, double>>[],
    pendingOps: 0,
    historyRows: 0,
    auditRows: 0,
    ownerUserId: null,
  );

  int get totalRows => tables.fold<int>(0, (a, t) => a + t.rows);

  /// «هل هناك بيانات مالية فعلية؟» — سجل التدقيق لا يُحتسب.
  bool get hasFinancialData =>
      totalRows > 0 || openings.isNotEmpty || pendingOps > 0;

  /// أكبر مساهم في الرصيد؟ يُستخدم لتفسير قيمة مثل «-1.00».
  FinancialTableRow? get biggest {
    FinancialTableRow? best;
    for (final t in tables) {
      if (t.rows == 0) continue;
      if (best == null || t.rows > best.rows) best = t;
    }
    return best;
  }
}

/// أدوات النطاق المحلي: مالك البيانات، التقرير، والتصفير المالي.
class FinancialScope {
  const FinancialScope._();

  /// مفتاح المالك في `_sync_state` (يبقى بعد التصفير، ويُحدَّث للحساب الجديد).
  static const String ownerKey = 'cloud_owner_user_id';

  /// الجداول التي تُمسح عند التصفير المالي فقط — **لا تُمسّ** بقية الجداول.
  static const List<String> wipeTables = <String>[
    'shop_days',
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
    'transfers',
    'openings',
    'money_shadow',
    '_ops',
    '_history',
    'audit_log',
  ];

  /// جداول «هل توجد بيانات مالية؟» (بلا سجل تدقيق ولا سجل تغييرات).
  static const List<String> dataTables = <String>[
    'shop_days',
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
    'transfers',
    'openings',
    'money_shadow',
  ];

  static const Map<String, (String, String)> labels = <String, (String, String)>{
    'shop_days': ('أيام المحل', 'Jours boutique'),
    'shop_expenses': ('مصاريف المحل', 'Dépenses boutique'),
    'shop_goods': ('سلع المحل', 'Marchandises boutique'),
    'home_income': ('دخل البيت', 'Revenus maison'),
    'home_expenses': ('مصاريف البيت', 'Dépenses maison'),
    'home_purchases': ('مشتريات البيت', 'Achats maison'),
    'home_goods': ('سلع البيت', 'Marchandises maison'),
    'transfers': ('التحويلات', 'Transferts'),
    'openings': ('الأرصدة الافتتاحية', 'Soldes d’ouverture'),
    'money_shadow': ('معاينة', 'Aperçu'),
  };

  /// مالك البيانات المحلية (null = غير مربوط بحساب سحابي بعد).
  static Future<String?> owner(DatabaseExecutor db) async {
    try {
      final rows = await db.query(
        '_sync_state',
        columns: <String>['value'],
        where: 'key = ?',
        whereArgs: <Object?>[ownerKey],
        limit: 1,
      );
      final v = rows.isEmpty ? null : rows.first['value'] as String?;
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeOwner(DatabaseExecutor db, String userId) async {
    await db.insert(
      '_sync_state',
      <String, Object?>{
        'key': ownerKey,
        'value': userId,
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// ربط نطاق البيانات بالحساب الحالي **بلا حذف** (اختيار المستخدم الصريح).
  static Future<void> bind(DatabaseExecutor db, String userId) =>
      _writeOwner(db, userId);

  /// هل توجد بيانات مالية تخصّ حساباً آخر/غير مربوط، والحساب الحالي مختلف؟
  static Future<bool> needsReset(DatabaseExecutor db, String userId) async {
    final current = await owner(db);
    if (current == userId) return false;
    return _hasData(db);
  }

  static Future<bool> _hasData(DatabaseExecutor db) async {
    for (final t in dataTables) {
      if (t == 'money_shadow') continue; // مشتق وظلّي
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $t');
      final n = (rows.first['c'] as num?)?.toInt() ?? 0;
      if (n > 0) return true;
    }
    return false;
  }

  static Future<int> _count(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  static Future<double?> _sum(DatabaseExecutor db, String table) async {
    // ليست كل الجداول فيها `amount` (shop_days، money_shadow)
    if (table == 'shop_days' || table == 'money_shadow') return null;
    final rows = await db.rawQuery('SELECT COALESCE(SUM(amount), 0) AS s FROM $table');
    return (rows.first['s'] as num?)?.toDouble() ?? 0;
  }

  /// تقرير كامل بلا أي كتابة.
  static Future<FinancialAudit> audit(DatabaseExecutor db) async {
    final tables = <FinancialTableRow>[];
    for (final t in dataTables) {
      final label = labels[t] ?? (t, t);
      final rows = await _count(db, t);
      tables.add(FinancialTableRow(
        table: t,
        labelAr: label.$1,
        labelFr: label.$2,
        rows: rows,
        sum: rows == 0 ? 0.0 : await _sum(db, t),
      ));
    }
    final openingRows = await db.query('openings', columns: <String>['box', 'amount']);
    final openings = <MapEntry<String, double>>[
      for (final r in openingRows)
        MapEntry(
          (r['box'] as String?) ?? '?',
          (r['amount'] as num?)?.toDouble() ?? 0,
        ),
    ];
    return FinancialAudit(
      tables: tables,
      openings: openings,
      pendingOps: await _count(db, '_ops'),
      historyRows: await _count(db, '_history'),
      auditRows: await _count(db, 'audit_log'),
      ownerUserId: await owner(db),
    );
  }

  /// تصفير **البيانات المالية فقط** في معاملة واحدة، ثم ربط النطاق بالحساب.
  ///
  /// يُحافظ على: `_sync_state` (معرّف الجهاز وبقية المفاتيح)، `meta` (اللغة
  /// والمظهر)، والجلسة والمفاتيح (خارج هذه القاعدة أصلاً).
  /// يُحذف: كل الجداول المالية + الأرصدة الافتتاحية + `opening_start_date` +
  /// `_ops` (طابور الرفع) + `_history` + سجل التدقيق.
  static Future<void> reset(Database db, {String? userId}) async {
    await db.transaction((txn) async {
      for (final t in wipeTables) {
        await txn.delete(t);
      }
      await txn.delete('meta', where: "key = 'opening_start_date'");
      final id = (userId ?? '').trim();
      if (id.isEmpty) {
        await txn.delete('_sync_state', where: 'key = ?', whereArgs: <Object?>[ownerKey]);
      } else {
        await _writeOwner(txn, id);
      }
    });
  }

  /// نص التقرير المعروض (عربي/فرنسي حسب لغة التطبيق).
  static List<String> reportLines(FinancialAudit a, {required bool arabic}) {
    final out = <String>[];
    for (final t in a.tables) {
      if (t.rows == 0) continue;
      if (t.table == 'openings' && a.openings.isNotEmpty) continue;
      final label = arabic ? t.labelAr : t.labelFr;
      final sum = t.sum;
      final money = (sum == null || sum == 0)
          ? ''
          : (arabic ? ' · المجموع ${_amount(sum)}' : ' · total ${_amount(sum)}');
      out.add('• $label: ${t.rows}$money');
    }
    for (final o in a.openings) {
      final box = _boxLabel(o.key, arabic);
      out.add(arabic
          ? '• رصيد افتتاحي ($box) = ${_amount(o.value)}'
          : '• Solde d’ouverture ($box) = ${_amount(o.value)}');
    }
    if (a.pendingOps > 0) {
      out.add(arabic
          ? '• عمليات بانتظار الرفع: ${a.pendingOps}'
          : '• Opérations en attente: ${a.pendingOps}');
    }
    return out;
  }

  static String _boxLabel(String box, bool arabic) {
    final m = <String, (String, String)>{
      'shop': ('المحل', 'Boutique'),
      'home': ('البيت', 'Maison'),
      'bank': ('البنك', 'Banque'),
      'savings': ('المدخرات', 'Épargne'),
    };
    final v = m[box];
    if (v == null) return box;
    return arabic ? v.$1 : v.$2;
  }

  static String _amount(double v) => '${v.toStringAsFixed(2)} DH';
}
