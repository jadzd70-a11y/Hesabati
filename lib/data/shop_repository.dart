import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';
import '../services/profit_calculator.dart';
import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'app_database.dart';

/// فئات النقود المعتمدة في المغرب (درهم) — مصدر واحد لواجهة العدّ والاختبارات.
const List<double> kCashDenominations = <double>[0.50, 1, 2, 5, 10, 20, 50];

/// أسباب أيام التوقف اليدوية في صفحة المحل (رموز ثابتة تُخزَّن محلياً).
const String kShopStopHoliday = 'holiday';
const String kShopStopSick = 'sick';
const String kShopStopSpecial = 'special';
const String kShopStopOther = 'other';
const String kShopStopWeekly = 'weekly_sunday';

const List<String> kShopStopReasons = <String>[
  kShopStopHoliday,
  kShopStopSick,
  kShopStopSpecial,
  kShopStopOther,
];

/// يوم توقف معروض في صفحة المحل — لا صف مالي ولا رصيد 0.00.
class ShopStopDay {
  final String date;
  final String reason;
  final String? note;

  /// الأحد: عطلة أسبوعية محسوبة تلقائياً (لا صف في `shop_stop_days`).
  final bool isWeekly;

  const ShopStopDay({
    required this.date,
    required this.reason,
    this.note,
    this.isWeekly = false,
  });
}

/// تحويل تفاصيل العدّ إلى JSON للتخزين (مفاتيح نصية للفئات).
String encodeCashCounts(Map<double, int> counts) {
  final clean = <String, int>{};
  for (final e in counts.entries) {
    if (e.value > 0) clean[_denomKey(e.key)] = e.value;
  }
  return jsonEncode(clean);
}

/// قراءة تفاصيل العدّ من JSON بأمان (أي تلف = خريطة فارغة، لا استثناء).
Map<double, int> decodeCashCounts(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return <double, int>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <double, int>{};
    final out = <double, int>{};
    for (final e in decoded.entries) {
      final denom = double.tryParse(e.key.toString());
      final count = e.value is num ? (e.value as num).toInt() : int.tryParse('${e.value}');
      if (denom == null || count == null || count <= 0) continue;
      if (!kCashDenominations.contains(denom)) continue;
      out[denom] = count;
    }
    return out;
  } catch (_) {
    return <double, int>{};
  }
}

String _denomKey(double d) => d == d.roundToDouble() ? d.toInt().toString() : d.toStringAsFixed(2);

/// قيد مالي عام (مصروف/سلعة/دخل…)
class LedgerEntry {
  final int? id;
  final String date;
  final double amount;
  final String? note;
  final String? source;
  const LedgerEntry({
    this.id,
    required this.date,
    required this.amount,
    this.note,
    this.source,
  });

  factory LedgerEntry.fromRow(Map<String, Object?> row, {String? source}) => LedgerEntry(
        id: row['id'] as int?,
        date: row['date'] as String,
        amount: (row['amount'] as num).toDouble(),
        note: row['note'] as String?,
        source: source,
      );
}

/// عرض يوم المحل — الدفتر اليومي كاملاً
class ShopDayView {
  final String date;
  final bool exists;
  final double lacisToday;
  final double worker;
  final double dailyProfit;
  final double expensesTotal;
  final double goodsTotal;
  final double prevLacis;

  /// **تاريخ آخر يوم عمل مسجَّل** الذي جاء منه `prevLacis` (null = لا يوم سابق).
  ///
  /// القاعدة: «لاكيس البارح» = لاكيس آخر يوم مسجَّل، لا تاريخ اليوم−1. فلو كان
  /// الأحد عطلة بلا سجل، فصباح الاثنين يعرض لاكيس السبت وهذا الحقل يحمل تاريخه.
  final String? previousRecordedDate;

  final double net;

  /// مجموع الكاش المسحوب من صندوق المحل لليوم والمحوَّل إلى صندوق البيت (مستقل تماماً عن مجموع لاكيس اليوم)
  double get cashToday => dailyProfit;

  /// لحظة إغلاق يوم العمل (null = غير مغلق بعد). الإغلاق لا يُنشئ يوماً جديداً
  /// ولا يغيّر أي رصيد تاريخي؛ هو فقط تثبيت لاكيس اليوم وتفاصيل العدّ.
  final String? closedAt;

  /// تفاصيل عدّ النقود المحفوظة مع اليوم (فئة ⇐ عدد)، فارغة إن لم يُجرَ عدّ.
  final Map<double, int> cashCounts;

  bool get isClosed => closedAt != null;

  /// مجموع العدّ (ليس دخلاً ولا يُضاف إلى لاكيس تلقائياً).
  double get cashCountTotal {
    var sum = 0.0;
    for (final e in cashCounts.entries) {
      sum += e.key * e.value;
    }
    return sum;
  }

  /// يوم بلا أي سجل ولا حركة (عطلة): لا يُعرض كيوم برصيد 0.00 ولا يُنشأ له سجل.
  bool get isClosedDay =>
      !exists &&
      expensesTotal == 0 &&
      goodsTotal == 0 &&
      dailyProfit == 0 &&
      worker == 0;

  const ShopDayView({
    required this.date,
    required this.exists,
    required this.lacisToday,
    required this.worker,
    required this.dailyProfit,
    required this.expensesTotal,
    required this.goodsTotal,
    required this.prevLacis,
    required this.net,
    this.previousRecordedDate,
    this.closedAt,
    this.cashCounts = const <double, int>{},
  });

  static const zero = ShopDayView(
    date: '',
    exists: false,
    lacisToday: 0,
    worker: 0,
    dailyProfit: 0,
    expensesTotal: 0,
    goodsTotal: 0,
    prevLacis: 0,
    net: 0,
    previousRecordedDate: null,
    closedAt: null,
    cashCounts: const <double, int>{},
  );
}

/// دفتر المحل — لاكيس، العامل، المصروفات، السلع، الربح اليومي والصافي
class ShopRepository {
  /// كاتب سجل العمليات — يكتب في `_ops`/`_history` فقط.
  final OpRecorder _recorder = OpRecorder();

  final DatabaseService _service;
  ShopRepository(this._service);

  Future<double> _sum(DatabaseExecutor db, String table, [String? where, List<Object?>? args]) async {
    final result = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM $table${where == null ? '' : ' WHERE $where'}',
      args,
    );
    return (result.first['s'] as num).toDouble();
  }

  /// هل في هذا التاريخ أي حركة حقيقية (مصروف/سلع) تجعل تسجيله مشروعاً؟
  Future<bool> _hasActivityEx(DatabaseExecutor db, String date) async {
    final exp = await _sum(db, 'shop_expenses', 'date = ?', <Object?>[date]);
    final goods = await _sum(db, 'shop_goods', 'date = ?', <Object?>[date]);
    return exp != 0 || goods != 0;
  }

  Future<double> _shopOpeningEx(DatabaseExecutor db) async {
    final rows = await db.query('openings', columns: ['amount'], where: "box = 'shop'", limit: 1);
    if (rows.isEmpty) return 0;
    return (rows.first['amount'] as num).toDouble();
  }

  /// آخر **يوم عمل مسجَّل** قبل التاريخ المعطى (لا التاريخ السابق بالتقويم).
  ///
  /// تُستثنى الأيام المغلقة لأنها لا تُسجَّل إطلاقاً: لا صف `shop_days` ولا
  /// رصيد 0.00. مثال: السبت مسجَّل، الأحد عطلة بلا سجل ⇒ صباح الاثنين يعيد
  /// السبت. ولو تكرّرت العطل يعود إلى أبعد يوم مسجَّل متاح.
  Future<({String? date, double? lacis})> _lastRecordedDayBeforeEx(
    DatabaseExecutor db,
    String date,
  ) async {
    final rows = await db.query(
      'shop_days',
      columns: ['date', 'lacis'],
      where: 'date < ?',
      whereArgs: [date],
      orderBy: 'date DESC',
      limit: 1,
    );
    if (rows.isEmpty) return (date: null, lacis: null);
    return (
      date: rows.first['date'] as String?,
      lacis: (rows.first['lacis'] as num).toDouble(),
    );
  }

  Future<double> _prevLacisBeforeEx(DatabaseExecutor db, String date) async {
    final last = await _lastRecordedDayBeforeEx(db, date);
    if (last.lacis == null) return _shopOpeningEx(db);
    return last.lacis!;
  }

  /// لاكيس **آخر يوم عمل مسجَّل** قبل التاريخ المعطى (أو الرصيد الافتتاحي للمحل
  /// إن لم يوجد أي يوم سابق). لا يُنشئ ولا يعدّل أي سجل.
  Future<double> prevLacisBefore(String date) async {
    final db = await _service.database;
    return _prevLacisBeforeEx(db, date);
  }

  /// تاريخ آخر يوم عمل مسجَّل قبل التاريخ المعطى (null = لا يوجد).
  Future<String?> lastRecordedDayBefore(String date) async {
    final db = await _service.database;
    final last = await _lastRecordedDayBeforeEx(db, date);
    return last.date;
  }

  /// أول يوم عمل سابق يحتاج إغلاقاً، بدءاً من أمس ونزولاً (حتى 60 يوماً).
  ///
  /// يُعتبر اليوم بحاجة للإغلاق إذا كان له صف في `shop_days` بلا `closed_at`،
  /// أو كانت له حركة (مصروف/سلع) بلا صف. الأيام الفارغة (عطلة) تُتجاوز ولا
  /// تُنشأ لها سجلات.
  Future<String?> pendingCloseDate({DateTime? today}) async {
    final now = today ?? await operationalToday();
    final base = DateTime(now.year, now.month, now.day);
    final db = await _service.database;
    for (var i = 1; i <= 60; i++) {
      final d = base.subtract(Duration(days: i));
      final iso = _iso(d);
      // يوم التوقف لا يُقترح لإغلاق مالي؛ لا يُنشأ له سجل ولا رصيد.
      if (await _isStopEx(db, iso)) continue;
      final rows = await db.query(
        'shop_days',
        columns: <String>['date', 'closed_at'],
        where: 'date = ?',
        whereArgs: <Object?>[iso],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        if (rows.first['closed_at'] == null) return iso;
        // يوم أحدث مغلق ⇒ لا تُعرض أيام أقدم (ترتيب الإغلاق محفوظ).
        return null;
      } else if (await _hasActivityEx(db, iso)) {
        return iso;
      }
    }
    return null;
  }

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// إزاحة تاريخ المحل التشغيلي: 0 = تاريخ حقيقي، 1 = متأخر يوماً واحداً.
  Future<int> dateOffsetDays() async {
    final db = await _service.database;
    final rows = await db.query(
      'shop_date_settings',
      columns: <String>['offset_days'],
      where: 'id = 1',
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    final value = (rows.first['offset_days'] as num?)?.toInt() ?? 0;
    return value.clamp(0, 1);
  }

  /// تعيين تأخير تاريخ المحل (0 أو 1 فقط). لا يمسّ أي يوم أو مبلغ.
  Future<void> setDateOffsetDays(int days) async {
    if (days != 0 && days != 1) {
      throw const HesabatiException(
        'تأخير تاريخ المحل المسموح هو يوم واحد فقط (0 أو 1).',
      );
    }
    final db = await _service.database;
    await db.insert(
      'shop_date_settings',
      <String, Object?>{
        'id': 1,
        'offset_days': days,
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// «اليوم» التشغيلي للمحل = التاريخ الحقيقي ناقص الإزاحة، بلا وقت.
  Future<DateTime> operationalToday({DateTime? realNow}) async {
    final now = realNow ?? DateTime.now();
    final offset = await dateOffsetDays();
    return DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: offset));
  }

  String _normalizeDate(String date) {
    final parsed = DateTime.tryParse(date);
    if (parsed == null) throw const HesabatiException('تاريخ غير صالح');
    return _iso(DateTime(parsed.year, parsed.month, parsed.day));
  }

  Future<bool> _isStopEx(DatabaseExecutor db, String date) async {
    final parsed = DateTime.tryParse(date);
    if (parsed != null && parsed.weekday == DateTime.sunday) return true;
    final rows = await db.query(
      'shop_stop_days',
      columns: <String>['date'],
      where: 'date = ?',
      whereArgs: <Object?>[date],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// هل هذا اليوم يوم توقف (أحد تلقائي أو يوم يدوي)؟
  Future<bool> isStopDay(String date) async {
    final db = await _service.database;
    return _isStopEx(db, _normalizeDate(date));
  }

  /// تفاصيل يوم التوقف، أو null إن كان يوم عمل.
  Future<ShopStopDay?> stopDayInfo(String date) async {
    final normalized = _normalizeDate(date);
    final db = await _service.database;
    final rows = await db.query(
      'shop_stop_days',
      where: 'date = ?',
      whereArgs: <Object?>[normalized],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return ShopStopDay(
        date: normalized,
        reason: (rows.first['reason'] as String?) ?? kShopStopOther,
        note: rows.first['note'] as String?,
      );
    }
    final parsed = DateTime.parse(normalized);
    if (parsed.weekday == DateTime.sunday) {
      return ShopStopDay(
        date: normalized,
        reason: kShopStopWeekly,
        isWeekly: true,
      );
    }
    return null;
  }

  /// كل أيام التوقف اليدوية (لا تشمل الأحد التلقائي).
  Future<List<ShopStopDay>> manualStopDays() async {
    final db = await _service.database;
    final rows = await db.query('shop_stop_days', orderBy: 'date ASC');
    return rows
        .map((r) => ShopStopDay(
              date: r['date'] as String,
              reason: (r['reason'] as String?) ?? kShopStopOther,
              note: r['note'] as String?,
            ))
        .toList();
  }

  /// تحديد يوم توقف يدوي. لا يُنشئ أي حركة مالية ولا يغيّر أي رصيد.
  Future<void> markStopDay({
    required String date,
    required String reason,
    String? note,
  }) async {
    final normalized = _normalizeDate(date);
    if (!kShopStopReasons.contains(reason)) {
      throw const HesabatiException('سبب يوم التوقف غير معروف.');
    }
    final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
    if (reason == kShopStopOther && cleanNote == null) {
      throw const HesabatiException('اكتب توضيحاً لسبب «سبب آخر».');
    }
    final parsed = DateTime.parse(normalized);
    if (parsed.weekday == DateTime.sunday) {
      throw const HesabatiException(
        'الأحد عطلة أسبوعية تلقائية — لا حاجة لتسجيله يدوياً.',
      );
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      // منع الخلط مع تأجيل حساب لاكيس: اليوم المعلّق له مسار آخر.
      final pending = await txn.query(
        'lacis_pending_days',
        columns: <String>['date'],
        where: 'date = ?',
        whereArgs: <Object?>[normalized],
        limit: 1,
      );
      if (pending.isNotEmpty) {
        throw const HesabatiException(
          'هذا اليوم معلّق لحساب لاكيس — أكمِل حسابه أو ألغِ التأجيل أولاً، '
          'ثم حدّده يوم توقف.',
        );
      }
      // لا نحوّل يوماً فيه بيانات مالية إلى يوم توقف (حفاظاً على السجلات).
      final day = await txn.query(
        'shop_days',
        columns: <String>['date'],
        where: 'date = ?',
        whereArgs: <Object?>[normalized],
        limit: 1,
      );
      final expense = await _sum(txn, 'shop_expenses', 'date = ?', <Object?>[normalized]);
      final goods = await _sum(txn, 'shop_goods', 'date = ?', <Object?>[normalized]);
      final transfer = await txn.query(
        'transfers',
        columns: <String>['id'],
        where: 'date = ?',
        whereArgs: <Object?>[normalized],
        limit: 1,
      );
      if (day.isNotEmpty || expense != 0 || goods != 0 || transfer.isNotEmpty) {
        throw const HesabatiException(
          'هذا اليوم فيه سجل أو حركات مالية — لا يمكن اعتباره يوم توقف. '
          'لم يُحذف أي شيء؛ احتفظ به كيوم عمل.',
        );
      }
      await txn.insert(
        'shop_stop_days',
        <String, Object?>{
          'date': normalized,
          'reason': reason,
          'note': cleanNote,
          'created_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// إلغاء يوم توقف يدوي (الأحد التلقائي لا يُلغى). لا يمسّ أي مبلغ أو سجل.
  Future<void> clearStopDay(String date) async {
    final normalized = _normalizeDate(date);
    final db = await _service.database;
    await db.delete('shop_stop_days',
        where: 'date = ?', whereArgs: <Object?>[normalized]);
  }

  Future<void> _assertWorkingDayEx(DatabaseExecutor db, String date) async {
    if (!await _isStopEx(db, date)) return;
    final rows = await db.query(
      'shop_stop_days',
      columns: <String>['reason'],
      where: 'date = ?',
      whereArgs: <Object?>[date],
      limit: 1,
    );
    final isWeekly = rows.isEmpty;
    final label = isWeekly ? 'الأحد عطلة أسبوعية' : 'هذا اليوم محدد كيوم توقف';
    throw HesabatiException(
      '$label — لا تُسجَّل حركة مالية ولا يُعتبر لاكيس اليوم صفراً. '
      'عُد إلى آخر يوم عمل مسجَّل.',
    );
  }

  /// ترك حساب لاكيس يوم عمل معلّقاً (بلا إنشاء صف مالي ولا تغيير أي رصيد).
  ///
  /// * التاريخ هو **تاريخ يوم العمل الأصلي** لا تاريخ وقت التأجيل.
  /// * يُرفض إن كان اليوم مغلقاً أو في المستقبل.
  /// * تكرار التأجيل لنفس اليوم لا يغيّر تاريخه الأصلي.
  Future<void> deferLacis(String date, {String? note}) async {
    final parsed = DateTime.tryParse(date);
    if (parsed == null) throw const HesabatiException('تاريخ غير صالح');
    final todayIso = _iso(await operationalToday());
    if (date.compareTo(todayIso) > 0) {
      throw const HesabatiException('لا يمكن تأجيل حساب يوم في المستقبل.');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await _assertWorkingDayEx(txn, date);
      final rows = await txn.query(
        'shop_days',
        columns: <String>['closed_at'],
        where: 'date = ?',
        whereArgs: <Object?>[date],
        limit: 1,
      );
      if (rows.isNotEmpty && rows.first['closed_at'] != null) {
        throw const HesabatiException('هذا اليوم مغلق مسبقاً — لا حاجة للتأجيل.');
      }
      final existing = await txn.query(
        'lacis_pending_days',
        columns: <String>['date', 'created_at'],
        where: 'date = ?',
        whereArgs: <Object?>[date],
        limit: 1,
      );
      if (existing.isEmpty) {
        await txn.insert('lacis_pending_days', <String, Object?>{
          'date': date,
          'note': note?.trim().isEmpty == true ? null : note?.trim(),
          'created_at': DateTime.now().toIso8601String(),
        });
      }
      // لا سجل في shop_days ولا أي عملية مالية: مجرد علامة.
    });
  }

  /// هل حساب لاكيس هذا اليوم معلّق صراحةً؟
  Future<bool> isLacisDeferred(String date) async {
    final db = await _service.database;
    final rows = await db.query(
      'lacis_pending_days',
      columns: <String>['date'],
      where: 'date = ?',
      whereArgs: <Object?>[date],
      limit: 1,
    );
    if (rows.isEmpty) return false;
    final day = await db.query(
      'shop_days',
      columns: <String>['closed_at'],
      where: 'date = ?',
      whereArgs: <Object?>[date],
      limit: 1,
    );
    return day.isEmpty || day.first['closed_at'] == null;
  }

  /// أقدم يوم عمل معلّق حسابه (بترتيب التاريخ الأصلي)، أو null.
  Future<String?> pendingLacisDate() async {
    final db = await _service.database;
    final rows = await db.query(
      'lacis_pending_days',
      columns: <String>['date'],
      orderBy: 'date ASC',
    );
    for (final row in rows) {
      final date = row['date'] as String?;
      if (date == null || date.isEmpty) continue;
      final day = await db.query(
        'shop_days',
        columns: <String>['closed_at'],
        where: 'date = ?',
        whereArgs: <Object?>[date],
        limit: 1,
      );
      if (day.isNotEmpty && day.first['closed_at'] != null) {
        // تنظيف علامة قديمة ليوم أُغلق بالفعل.
        await db.delete('lacis_pending_days',
            where: 'date = ?', whereArgs: <Object?>[date]);
        continue;
      }
      return date;
    }
    return null;
  }

  /// حذف علامة التأجيل يدوياً (إلغاء التأجيل) — لا يمسّ أي مبلغ.
  Future<void> cancelLacisDeferral(String date) async {
    final db = await _service.database;
    await db.delete('lacis_pending_days',
        where: 'date = ?', whereArgs: <Object?>[date]);
  }


  /// رصيد صندوق المحل الحالي (آخر لاكيس محفوظ، أو الرصيد الافتتاحي للمحل)
  Future<double> shopBalance() async {
    final db = await _service.database;
    final rows = await db.query(
      'shop_days',
      columns: ['lacis'],
      orderBy: 'date DESC',
      limit: 1,
    );
    if (rows.isEmpty) return _shopOpeningEx(db);
    return (rows.first['lacis'] as num).toDouble();
  }

  Future<ShopDayView> getDay(String date) async {
    final db = await _service.database;
    final rows = await db.query('shop_days', where: 'date = ?', whereArgs: [date], limit: 1);
    final expenses = await _sum(db, 'shop_expenses', 'date = ?', [date]);
    final goods = await _sum(db, 'shop_goods', 'date = ?', [date]);
    final last = await _lastRecordedDayBeforeEx(db, date);
    final prev = last.lacis ?? await _shopOpeningEx(db);
    if (rows.isEmpty) {
      return ShopDayView(
        date: date,
        exists: false,
        lacisToday: 0,
        worker: 0,
        dailyProfit: 0,
        expensesTotal: expenses,
        goodsTotal: goods,
        prevLacis: prev,
        previousRecordedDate: last.date,
        closedAt: null,
        cashCounts: const <double, int>{},
        // يوم بلا سجل وبلا أي حركة ليس خسارة: لا يُخصم لاكيس البارح من صفر.
        // (إن وُجد مصروف/سلع بلا سجل نحسب المعادلة كما هي.)
        net: (expenses == 0 && goods == 0)
            ? 0
            : ProfitCalculator.netProfit(
                lacisToday: 0,
                worker: 0,
                expensesTotal: expenses,
                goodsTotal: goods,
                dailyProfit: 0,
                prevLacis: prev,
              ),
      );
    }
    final row = rows.first;
    final lacis = (row['lacis'] as num).toDouble();
    final worker = (row['worker'] as num).toDouble();
    final profit = (row['daily_profit'] as num).toDouble();
    return ShopDayView(
      date: date,
      exists: true,
      lacisToday: lacis,
      worker: worker,
      dailyProfit: profit,
      expensesTotal: expenses,
      goodsTotal: goods,
      prevLacis: prev,
      previousRecordedDate: last.date,
      closedAt: row['closed_at'] as String?,
      cashCounts: decodeCashCounts(row['cash_count']),
      net: ProfitCalculator.netProfit(
        lacisToday: lacis,
        worker: worker,
        expensesTotal: expenses,
        goodsTotal: goods,
        dailyProfit: profit,
        prevLacis: prev,
      ),
    );
  }

  /// مزامنة تحويل واحد فقط لليوم (`shop_to_home`) في جدول `transfers` دون أي تكرار
  Future<void> _syncShopToHomeTransfer(
    DatabaseExecutor txn, {
    required String date,
    required double cashToday,
    required String now,
    String? note,
  }) async {
    final existing = await txn.query(
      'transfers',
      columns: ['id', 'note'],
      where: "kind = 'shop_to_home' AND date = ?",
      whereArgs: [date],
      orderBy: 'id ASC',
    );
    if (cashToday == 0) {
      if (existing.isNotEmpty) {
        await txn.delete('transfers', where: "kind = 'shop_to_home' AND date = ?", whereArgs: [date]);
        await _service.audit(txn, 'transfers', 'delete', 'shop_to_home $date cleared');
      }
      return;
    }

    if (existing.isEmpty) {
      await txn.insert('transfers', {
        'kind': 'shop_to_home',
        'date': date,
        'amount': cashToday,
        'note': note?.trim().isEmpty == true ? null : note?.trim(),
        'created_at': now,
      });
      await _service.audit(txn, 'transfers', 'upsert', 'shop_to_home $date amount=$cashToday');
      return;
    }

    final keepId = (existing.first['id'] as num).toInt();
    final existingNote = existing.first['note'] as String?;
    final effectiveNote = (note != null && note.trim().isNotEmpty) ? note.trim() : existingNote;

    await txn.update(
      'transfers',
      {
        'amount': cashToday,
        'note': effectiveNote,
      },
      where: 'id = ?',
      whereArgs: [keepId],
    );
    if (existing.length > 1) {
      await txn.delete(
        'transfers',
        where: "kind = 'shop_to_home' AND date = ? AND id != ?",
        whereArgs: [date, keepId],
      );
    }
    await _service.audit(txn, 'transfers', 'upsert', 'shop_to_home $date amount=$cashToday');
  }

  /// حفظ يوم المحل — `lacisToday` قيمة مطلقة = المال **المتبقي** في الصندوق بعد
  /// إخراج الكاش (النموذج B)، و`dailyProfit` هو «الكاش اليوم» (مبلغ التحويل).
  /// لا يُخصم الكاش من `lacis` هنا ولا في `saveCashToday`، حتى لا يقع خصم مزدوج.
  /// المرآة «محل ← بيت» تُحدَّث لصف واحد فقط لنفس اليوم (لا تكرار أبداً).
  Future<void> saveDay({
    required String date,
    required num lacisToday,
    required num worker,
    required num dailyProfit,
    Map<double, int>? counts,
  }) async {
    final lacis = lacisToday.toDouble();
    final wrk = worker.toDouble();
    final profit = dailyProfit.toDouble();
    if (!lacis.isFinite || !wrk.isFinite || !profit.isFinite) {
      throw const HesabatiException('قيم غير صالحة');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await _assertWorkingDayEx(txn, date);
      final existing = await txn.query('shop_days', columns: ['date'], where: 'date = ?', whereArgs: [date], limit: 1);
      final now = DateTime.now().toIso8601String();
      if (existing.isEmpty) {
        // يوم عطلة: لا يُنشأ له سجل مالي تلقائياً ولا يُسجَّل كيوم برصيد 0.00.
        // يُسمح بالتسجيل فقط عند وجود قيمة حقيقية أو حركة (مصروف/سلع) في اليوم.
        if (lacis == 0 && wrk == 0 && profit == 0 && !await _hasActivityEx(txn, date)) {
          throw const HesabatiException(
            'هذا اليوم بلا أي حركة مالية (عطلة): لم يُنشأ سجل، ولا يتغيّر أي حساب سابق. '
            'أدخل لاكيس أو كاشاً حقيقياً إن كان المحل يعمل.',
          );
        }
        await txn.insert('shop_days', {
          'date': date,
          'lacis': lacis,
          'worker': wrk,
          'daily_profit': profit,
          'created_at': now,
          'updated_at': now,
          if (counts != null) 'cash_count': encodeCashCounts(counts),
        });
      } else {
        await txn.update(
          'shop_days',
          {
            'lacis': lacis,
            'worker': wrk,
            'daily_profit': profit,
            'updated_at': now,
            if (counts != null) 'cash_count': encodeCashCounts(counts),
          },
          where: 'date = ?',
          whereArgs: [date],
        );
      }
      await _service.audit(txn, 'shop_days', existing.isEmpty ? 'create' : 'update',
          'date=$date lacis=$lacis worker=$wrk profit=$profit');

      // سجل للمزامنة: يوم المحل مصدر مستقل، والمرآة تُشتق منه ولا تُسجَّل.
      final dayRow = <String, Object?>{
        'date': date,
        'lacis': lacis,
        'worker': wrk,
        'daily_profit': profit,
        'created_at': existing.isEmpty ? now : (existing.first['created_at'] as String? ?? now),
        'updated_at': now,
      };
      await _recorder.record(
        txn,
        entity: 'shop_days',
        entityKey: date,
        type: existing.isEmpty ? OpType.insert : OpType.update,
        before: existing.isEmpty ? null : existing.first,
        after: dayRow,
      );

      await _syncShopToHomeTransfer(txn, date: date, cashToday: profit, now: now);
    });
  }

  /// إغلاق يوم عمل (تاريخ اليوم نفسه أو يوم سابق لم يُغلق) — **لا يُنشئ سجلاً
  /// بتاريخ اليوم إن كان المستخدم يُغلق يوماً سابقاً**؛ كل شيء يُحفظ على تاريخ
  /// اليوم المُغلق نفسه.
  ///
  /// * يمنع إغلاق نفس اليوم مرتين (`closed_at` موجود مسبقاً).
  /// * يمنع إغلاق يوم أقدم بعد إغلاق يوم أحدث (ترتيب الأيام).
  /// * يحفظ تفاصيل العدّ في `cash_count` ولا يعتبرها دخلاً جديداً.
  /// * لا يلمس `daily_profit` (قاعدة النموذج B: الكاش لا يُخصم من لاكيس).
  Future<void> closeDay({
    required String date,
    required num lacisToday,
    Map<double, int>? counts,
  }) async {
    final lacis = lacisToday.toDouble();
    if (!lacis.isFinite || lacis < 0) {
      throw const HesabatiException('مبلغ لاكيس غير صالح');
    }
    // لا يُسمح باختلاف مجموع الآلة عن لاكيس المحفوظ.
    if (counts != null && counts.values.any((c) => c > 0)) {
      var counted = 0.0;
      for (final e in counts.entries) {
        counted += e.key * e.value;
      }
      if ((counted - lacis).abs() > 0.005) {
        throw HesabatiException(
            'مجموع الآلة (${counted.toStringAsFixed(2)} DH) لا يطابق لاكيس '
            '(${lacis.toStringAsFixed(2)} DH). اعتمد المجموع أو صحّحه أولاً.');
      }
    }
    final todayIso = _iso(await operationalToday());
    if (date.compareTo(todayIso) > 0) {
      throw const HesabatiException('لا يمكن إغلاق يوم في المستقبل.');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await _assertWorkingDayEx(txn, date);
      final rows = await txn.query(
        'shop_days',
        where: 'date = ?',
        whereArgs: <Object?>[date],
        limit: 1,
      );
      final existing = rows.isEmpty ? null : Map<String, Object?>.from(rows.first);
      if (existing != null && existing['closed_at'] != null) {
        throw const HesabatiException('تم إغلاق هذا اليوم مسبقاً — لا يمكن إغلاقه مرتين.');
      }
      final later = await txn.query(
        'shop_days',
        columns: <String>['date'],
        where: 'date > ? AND closed_at IS NOT NULL',
        whereArgs: <Object?>[date],
        limit: 1,
      );
      if (later.isNotEmpty) {
        throw const HesabatiException(
            'لا يمكن إغلاق يوم أقدم بعد إغلاق يوم أحدث — أغلق الأيام بالترتيب.');
      }
      final hasAny = existing != null ||
          lacis > 0 ||
          (counts != null && counts.values.any((c) => c > 0)) ||
          await _hasActivityEx(txn, date);
      if (!hasAny) {
        throw const HesabatiException(
            'لا يوجد أي مبلغ أو حركة في هذا اليوم: لم يُنشأ سجل ولم يُغلق شيء.');
      }

      final now = DateTime.now().toIso8601String();
      final countJson = counts == null ? null : encodeCashCounts(counts);
      final worker = existing == null ? 0.0 : (existing['worker'] as num).toDouble();
      final profit = existing == null ? 0.0 : (existing['daily_profit'] as num).toDouble();

      if (existing == null) {
        await txn.insert('shop_days', <String, Object?>{
          'date': date,
          'lacis': lacis,
          'worker': worker,
          'daily_profit': profit,
          'cash_count': countJson,
          'closed_at': now,
          'created_at': now,
          'updated_at': now,
        });
      } else {
        await txn.update(
          'shop_days',
          <String, Object?>{
            'lacis': lacis,
            'cash_count': countJson ?? existing['cash_count'],
            'closed_at': now,
            'updated_at': now,
          },
          where: 'date = ?',
          whereArgs: <Object?>[date],
        );
      }
      await _service.audit(txn, 'shop_days', existing == null ? 'create' : 'update',
          'close day=$date lacis=$lacis counted=${countJson != null}');
      final dayRow = <String, Object?>{
        'date': date,
        'lacis': lacis,
        'worker': worker,
        'daily_profit': profit,
        'created_at': existing?['created_at'] ?? now,
        'updated_at': now,
      };
      await _recorder.record(
        txn,
        entity: 'shop_days',
        entityKey: date,
        type: existing == null ? OpType.insert : OpType.update,
        before: existing,
        after: dayRow,
      );
      await _syncShopToHomeTransfer(txn, date: date, cashToday: profit, now: now);
      // اكتمل الحساب: تُحذف علامة التأجيل نهائياً (مرة واحدة فقط).
      await txn.delete('lacis_pending_days',
          where: 'date = ?', whereArgs: <Object?>[date]);
    });
  }

  /// إضافة مبلغ **مقبوض نقداً** (مثل أداء عملية ترقيم) إلى صندوق المحل.
  ///
  /// * يزيد «لاكيس اليوم» بالمبلغ فقط — لا يلمس «الكاش اليوم» ولا التحويل
  ///   الداخلي ولا الأيام الأخرى.
  /// * إن لم يكن لليوم سجل: يُنشأ بلاكيس اليوم السابق + المبلغ.
  /// * تُستعمل من وضع التجربة فقط (قاعدة في الذاكرة) — لا تُستدعى في الإنتاج.
  Future<void> addCashIncome({
    required String date,
    required num amount,
    String? note,
  }) async {
    final value = amount.toDouble();
    if (!value.isFinite || value == 0) {
      throw const HesabatiException('المبلغ غير صالح');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await _assertWorkingDayEx(txn, date);
      final existing = await txn.query('shop_days',
          where: 'date = ?', whereArgs: <Object?>[date], limit: 1);
      final now = DateTime.now().toIso8601String();
      final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
      if (existing.isEmpty) {
        final base = await _prevLacisBeforeEx(txn, date);
        final row = <String, Object?>{
          'date': date,
          'lacis': base + value,
          'worker': 0.0,
          'daily_profit': 0.0,
          'created_at': now,
          'updated_at': now,
        };
        await txn.insert('shop_days', row);
        await _service.audit(txn, 'shop_days', 'create', 'plate cash $date amount=$value');
        await _recorder.record(txn,
            entity: 'shop_days', entityKey: date, type: OpType.insert, after: row);
      } else {
        final before = existing.first;
        final lacis = ((before['lacis'] as num?) ?? 0).toDouble() + value;
        await txn.update(
          'shop_days',
          <String, Object?>{'lacis': lacis, 'updated_at': now},
          where: 'date = ?',
          whereArgs: <Object?>[date],
        );
        await _service.audit(txn, 'shop_days', 'update', 'plate cash $date amount=$value');
        await _recorder.record(
          txn,
          entity: 'shop_days',
          entityKey: date,
          type: OpType.update,
          before: before,
          after: <String, Object?>{...before, 'lacis': lacis, 'updated_at': now},
        );
      }
      await _service.audit(txn, 'shop_days', 'note', cleanNote ?? '');
    });
  }

  /// حفظ أو تعديل «مجموع الكاش اليوم» — **النموذج B المعتمد**.
  ///
  /// طريقة العمل المعتمدة: يُخرج التاجر الكاش من المحل ويحوّله للبيت **أولاً**،
  /// ثم يعدّ ما تبقّى في الصندوق ويسجّله في «مجموع لاكيس اليوم».
  ///
  /// قواعد هذا النموذج:
  /// 1. **لا يُخصم الكاش من `lacis` إطلاقاً** — `lacis` يبقى مطابقاً للمبلغ
  ///    المُدخل لأنه يمثّل المال المتبقي فعلياً في الصندوق بعد إخراج الكاش.
  /// 2. `daily_profit` = «الكاش اليوم» = مبلغ التحويل «محل ← بيت» تلقائياً.
  /// 3. التحويل يُسجَّل في صف مرآة واحد (`shop_to_home`) داخل نفس المعاملة،
  ///    بلا تكرار ولا تجميع: تعديل الكاش يحدّث نفس الصف.
  /// 4. التحويل الداخلي ليس دخلاً جديداً ولا ربحاً إضافياً: لا يُضاف إلى `lacis`
  ///    ولا يُحسب مرتين في التقارير، ويظهر في تقرير البيت كـ«تحويل داخلي».
  /// 5. لا يُحذف أي صف مالي قديم، ولا تُمسّ الأيام الأخرى.
  Future<void> saveCashToday({
    required String date,
    required num cashToday,
    String? note,
  }) async {
    final cash = cashToday.toDouble();
    if (!cash.isFinite || cash < 0) {
      throw const HesabatiException('المبلغ غير صالح');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await _assertWorkingDayEx(txn, date);
      final existing = await txn.query('shop_days', where: 'date = ?', whereArgs: [date], limit: 1);
      final now = DateTime.now().toIso8601String();
      if (existing.isEmpty) {
        // كاش صفري في يوم بلا سجل ولا حركة = عطلة: لا يُنشأ صف.
        if (cash == 0 && !await _hasActivityEx(txn, date)) {
          throw const HesabatiException(
            'لا يوجد كاش ولا حركة في هذا اليوم (عطلة): لم يُنشأ سجل مالي.',
          );
        }
        // لا يوجد صف لليوم بعد: يُنشأ بلاكيس البارحة كما هو (لا يُخترع رقم ولا
        // يُخصم شيء)، ثم يعدّله التاجر عند إدخال لاكيس الصندوق المتبقي.
        final baseLacis = await _prevLacisBeforeEx(txn, date);
        await txn.insert('shop_days', {
          'date': date,
          'lacis': baseLacis,
          'worker': 0.0,
          'daily_profit': cash,
          'created_at': now,
          'updated_at': now,
        });
      } else {
        // `lacis` لا يُمسّ: هو المال المتبقي بعد إخراج الكاش.
        await txn.update(
          'shop_days',
          {'daily_profit': cash, 'updated_at': now},
          where: 'date = ?',
          whereArgs: [date],
        );
      }
      await _service.audit(
        txn,
        'shop_days',
        existing.isEmpty ? 'create' : 'update',
        'date=$date cashToday=$cash lacis_untouched=true (model B)',
      );

      // سجل للمزامنة: «كاش اليوم» هو التغيير الوحيد على صف اليوم.
      final dayRow = <String, Object?>{
        'date': date,
        'lacis': existing.isEmpty
            ? await _prevLacisBeforeEx(txn, date)
            : (existing.first['lacis'] as num).toDouble(),
        'worker': existing.isEmpty ? 0.0 : (existing.first['worker'] as num).toDouble(),
        'daily_profit': cash,
        'created_at':
            existing.isEmpty ? now : (existing.first['created_at'] as String? ?? now),
        'updated_at': now,
      };
      await _recorder.record(
        txn,
        entity: 'shop_days',
        entityKey: date,
        type: existing.isEmpty ? OpType.insert : OpType.update,
        before: existing.isEmpty ? null : existing.first,
        after: dayRow,
      );

      // المرآة: صف واحد فقط، مبلغه = الكاش بالضبط (لا تجميع ولا تكرار).
      await _syncShopToHomeTransfer(
        txn,
        date: date,
        cashToday: cash,
        now: now,
        note: note,
      );
    });
  }

  /// التحويل «محل ← بيت» لم يبقَ عملية مستقلة: مبلغه = «مجموع الكاش اليوم».
  ///
  /// مُبقاة للتوافق مع الاستدعاءات القديمة والاختبارات، وتُحوِّل العملية إلى حفظ
  /// «الكاش اليوم» بنفس المبلغ — بلا أي خصم من `lacis` (النموذج B).
  /// الواجهة لا تعرض حقلاً لتعديل مبلغ التحويل إطلاقاً.
  Future<void> transferToHome({
    required String date,
    required num amount,
    String? note,
  }) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    await saveCashToday(date: date, cashToday: value, note: note);
  }

  Future<void> addExpense(String date, num amount, String? note) =>
      _addEntry('shop_expenses', date, amount, note);

  Future<void> addGoods(String date, num amount, String? note) =>
      _addEntry('shop_goods', date, amount, note);

  Future<void> updateExpense(int id, num amount, String? note) =>
      _updateEntry('shop_expenses', id, amount, note);

  Future<void> deleteExpense(int id) =>
      _deleteEntry('shop_expenses', id);

  Future<void> updateGoods(int id, num amount, String? note) =>
      _updateEntry('shop_goods', id, amount, note);

  Future<void> deleteGoods(int id) =>
      _deleteEntry('shop_goods', id);

  Future<void> _addEntry(String table, String date, num amount, String? note) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    final db = await _service.database;
    final uid = uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'date': date,
      'amount': value,
      'note': note == null || note.trim().isEmpty ? null : note.trim(),
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.transaction((txn) async {
      await _assertWorkingDayEx(txn, date);
      await txn.insert(table, row);
      await _service.audit(txn, table, 'insert', 'date=$date amount=$value');
      // كان هذا الموضع بلا سجل مزامنة ⇒ مصاريف/سلع المحل لا تغادر الجهاز أبداً.
      await _recorder.record(
        txn,
        entity: table,
        entityKey: uid,
        type: OpType.insert,
        after: row,
      );
    });
  }

  Future<void> _updateEntry(String table, int id, num amount, String? note) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
    final db = await _service.database;
    await db.transaction((txn) async {
      // الصف يُقرأ قبل التعديل: لازمة لالتقاط `uuid` ولقطة `before`.
      final rows = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) {
        throw const HesabatiException('السجل غير موجود');
      }
      final before = Map<String, Object?>.from(rows.first);
      await _assertWorkingDayEx(txn, (before['date'] as String?) ?? '');
      var uid = before['uuid'] as String?;
      if (uid == null || uid.isEmpty) {
        uid = uuidV4();
        await txn.update(table, {'uuid': uid}, where: 'id = ?', whereArgs: [id]);
      }
      await txn.update(
        table,
        {'amount': value, 'note': cleanNote},
        where: 'id = ?',
        whereArgs: [id],
      );
      await _service.audit(txn, table, 'update', 'id=$id amount=$value');
      await _recorder.record(
        txn,
        entity: table,
        entityKey: uid,
        type: OpType.update,
        before: before,
        after: <String, Object?>{...before, 'uuid': uid, 'amount': value, 'note': cleanNote},
      );
    });
  }

  Future<void> _deleteEntry(String table, int id) async {
    final db = await _service.database;
    await db.transaction((txn) async {
      final rows = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      final before = rows.isEmpty ? null : Map<String, Object?>.from(rows.first);
      if (before != null) {
        await _assertWorkingDayEx(txn, (before['date'] as String?) ?? '');
      }
      await txn.delete(table, where: 'id = ?', whereArgs: [id]);
      await _service.audit(txn, table, 'delete', 'id=$id');
      if (before != null) {
        final uid = (before['uuid'] as String?)?.trim();
        await _recorder.record(
          txn,
          entity: table,
          entityKey: (uid == null || uid.isEmpty) ? 'id:$id' : uid,
          type: OpType.delete,
          before: before,
        );
      }
    });
  }

  Future<List<LedgerEntry>> expensesFor(String date) => _entriesFor('shop_expenses', date);
  Future<List<LedgerEntry>> goodsFor(String date) => _entriesFor('shop_goods', date);

  Future<List<LedgerEntry>> _entriesFor(String table, String date) async {
    final db = await _service.database;
    final rows = await db.query(table, where: 'date = ?', whereArgs: [date], orderBy: 'id ASC');
    return rows.map(LedgerEntry.fromRow).toList();
  }
}
