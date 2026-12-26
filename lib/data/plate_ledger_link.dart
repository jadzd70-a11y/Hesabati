import 'app_database.dart';
import 'ledger_repository.dart';
import 'plates_repository.dart';
import 'shop_repository.dart';

/// جسر محاسبي **لتجربة فقط** بين عمليات الترقيم والمحل/البنك.
///
/// القواعد المعتمدة:
/// * **المقبوض فقط** يدخل الأرصدة؛ المتبقي مستحقّ لا مال موجود.
/// * أداء نقدي ⇒ يزيد صندوق المحل (لاكيس اليوم) في قاعدة التجربة.
/// * أداء بنكي/تحويل/شيك ⇒ يُسجَّل دخلاً مرة واحدة ثم يُنقل داخلياً إلى البنك
///   (التحويل ليس دخلاً جديداً).
/// * تكلفة المواد **لا تُسجَّل مصروفاً هنا** لأن شراء السلع مُسجَّل مرة واحدة
///   عند الشراء؛ استهلاك المواد يظهر في تقرير العمليات لتكلفة الربح فقط.
/// * لا خصم مكرر: يُحفظ ما رُحّل لكل عملية، ويُرحَّل **الفرق** فقط بين المقبوض
///   الحالي والمُرحَّل سابقاً (زيادة أو تخفيض).
/// * يُستدعى فقط في وضع التجربة (قاعدة الذاكرة). عند إيقاف التجربة يُصفَّر السجل
///   فلا يبقى أثر ولا تُضاعف أي مبالغ.
class PlateLedgerLink {
  PlateLedgerLink._();

  /// ما رُحّل فعلاً لكل عملية (بالدرهم) — في الذاكرة فقط.
  static final Map<String, double> _posted = <String, double>{};

  static final List<PlatePosting> _log = <PlatePosting>[];

  /// سجل ما رُحّل (لعرضه في التقارير/الاختبارات).
  static List<PlatePosting> get log => List<PlatePosting>.unmodifiable(_log);

  static double postedFor(String jobUuid) => _posted[jobUuid] ?? 0;

  static void reset() {
    _posted.clear();
    _log.clear();
  }

  static bool isBankMethod(String method) {
    final m = method.trim().toLowerCase();
    if (m.isEmpty) return false;
    return m.contains('تحويل') ||
        m.contains('بنك') ||
        m.contains('شيك') ||
        m.contains('virement') ||
        m.contains('banque') ||
        m.contains('cheque') ||
        m.contains('chèque');
  }

  /// يُزامن المقبوض من عملية ترقيم مع المحل/البنك — الفرق فقط، مرة واحدة.
  /// يُعيد المبلغ الذي رُحّل فعلاً في هذه النداء (0 إن لا شيء جديد).
  static Future<double> sync({
    required DatabaseService service,
    required PlateJob job,
    String method = '',
    double? collectedOverride,
  }) async {
    final collected = collectedOverride ?? job.paid;
    final already = _posted[job.uuid] ?? 0.0;
    final delta = double.parse((collected - already).toStringAsFixed(2));
    if (delta.abs() < 0.005) return 0;
    await _apply(service: service, job: job, delta: delta, method: method);
    _posted[job.uuid] = collected;
    return delta;
  }

  /// عكس ترحيل عملية (حذف/إلغاء): يُرجع المبلغ من نفس المكان بلا مضاعفة.
  static Future<void> unpost({
    required DatabaseService service,
    required PlateJob job,
    String method = '',
  }) async {
    final already = _posted[job.uuid] ?? 0.0;
    if (already.abs() < 0.005) return;
    await _apply(service: service, job: job, delta: -already, method: method);
    _posted[job.uuid] = 0;
  }

  static Future<void> _apply({
    required DatabaseService service,
    required PlateJob job,
    required double delta,
    String method = '',
  }) async {
    final date = job.date.length >= 10 ? job.date.substring(0, 10) : job.date;
    final note = 'ترقيم ${job.plateNo.isEmpty ? job.customerName : job.plateNo}';
    final bank = isBankMethod(method);
    if (delta > 0) {
      if (bank) {
        await LedgerRepository(service)
            .depositIncomeToBank(date: date, amount: delta, note: '$note (بنكي)');
      } else {
        await ShopRepository(service)
            .addCashIncome(date: date, amount: delta, note: '$note (نقدي)');
      }
    } else {
      final back = -delta;
      if (bank) {
        await LedgerRepository(service).addHomeExpense(date, back, '$note (تعديل بنكي)');
        await LedgerRepository(service)
            .bankWithdrawal(date: date, amount: back, note: '$note (تعديل)');
      } else {
        await ShopRepository(service)
            .addCashIncome(date: date, amount: -back, note: '$note (تعديل نقدي)');
      }
    }
    _log.add(PlatePosting(
      jobUuid: job.uuid,
      date: date,
      amount: delta,
      bank: bank,
      label: note,
      at: DateTime.now(),
    ));
  }

  /// يعيد ترحيل عمليات موجودة (مثل بيانات التجربة النموذجية) بلا تكرار.
  static Future<void> syncAll({
    required DatabaseService service,
    required List<PlateJob> jobs,
    Map<String, String> methods = const <String, String>{},
  }) async {
    for (final job in jobs) {
      await sync(service: service, job: job, method: methods[job.uuid] ?? '');
    }
  }
}

/// سطر ترحيل محاسبي لعملية ترقيم.
class PlatePosting {
  final String jobUuid;
  final String date;
  final double amount;
  final bool bank;
  final String label;
  final DateTime at;

  const PlatePosting({
    required this.jobUuid,
    required this.date,
    required this.amount,
    required this.bank,
    required this.label,
    required this.at,
  });
}
