/// لوحة ترقيم السيارات المغربية — بيانات مستقلة تماماً عن المحل/البيت/البنك.
///
/// * كل صف مرتبط بهوية المالك (`owner_uid`)، وكل استعلام مقيّد بها.
/// * الثمن الإجمالي والمدفوع والمتبقي غير قابلة للسالب، والمدفوع ≤ الإجمالي.
/// * المدفوع مشتقّ من سجل الأداءات (`plate_payments`) — لا رقم مزدوج المصدر.
/// * كل إضافة/تعديل/حذف يُسجَّل في سجل المزامنة (`_ops`) عبر [OpRecorder]
///   داخل نفس المعاملة، فيصل إلى السحابة ولا يضيع بعد إعادة التثبيت.
library;

import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';
import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'app_database.dart';
import 'owner_access.dart';

/// نوع الجودة — اختيار إجباري من أربعة فقط.
enum PlateQuality {
  frenchLayer, // طبع قشر فرنسية
  germanLayer, // طبع قشر ألمانية
  germanPaint, // صباغة ألمانية
  frenchPaint; // صباغة فرنسية

  static PlateQuality? parse(Object? raw) {
    for (final q in PlateQuality.values) {
      if (q.name == raw) return q;
    }
    return null;
  }
}

/// نوع المركبة — يغيّر شكل معاينة اللوحة داخل التطبيق.
enum PlateVehicle {
  car, // سيارة
  motorcycle; // دراجة نارية

  static PlateVehicle parse(Object? raw) {
    for (final v in PlateVehicle.values) {
      if (v.name == raw) return v;
    }
    return PlateVehicle.car;
  }
}

/// الكاج (إطار حماية اللوحة) — القائمة قابلة للتوسيع مستقبلاً.
///
/// يُحفظ في القاعدة بالاسم (`name`) فلا يتأثر بإعادة الترتيب.
enum PlateCage {
  none, // بدون كاج
  carNormal, // كاج عادي للسيارة
  motorcycleNormal; // كاج عادي للدراجة النارية

  static PlateCage parse(Object? raw) {
    for (final c in PlateCage.values) {
      if (c.name == raw) return c;
    }
    return PlateCage.none;
  }

  /// الكاجات المقترحة لنوع مركبة معيّن (مع إبقاء أي قيمة أخرى محفوظة).
  static List<PlateCage> forVehicle(PlateVehicle vehicle) => vehicle == PlateVehicle.car
      ? const <PlateCage>[PlateCage.none, PlateCage.carNormal]
      : const <PlateCage>[PlateCage.none, PlateCage.motorcycleNormal];
}

/// حالة الأداء — مشتقّة من المقارنة بين المدفوع والإجمالي.
enum PlatePayStatus {
  paid,
  deposit,
  unpaid;

  static PlatePayStatus? parse(Object? raw) {
    for (final s in PlatePayStatus.values) {
      if (s.name == raw) return s;
    }
    return null;
  }

  static PlatePayStatus compute({required double total, required double paid}) {
    if (total <= 0) return PlatePayStatus.unpaid;
    if (paid <= 0) return PlatePayStatus.unpaid;
    if (paid >= total - 0.005) return PlatePayStatus.paid;
    return PlatePayStatus.deposit;
  }
}

class PlateJob {
  final String uuid;
  final String date;
  final String customerName;
  final String cin;
  final String plateNo;
  final PlateQuality quality;
  final double total;
  final double paid;
  final double remaining;
  final PlatePayStatus status;
  final String? notes;
  final String createdAt;
  final String updatedAt;

  /// نوع المركبة (سيارة/دراجة) — يحدّد شكل معاينة اللوحة.
  final PlateVehicle vehicle;
  /// أرقام اللوحة (مثال: 12345).
  final String plateDigits;
  /// الحروف العربية في اللوحة (مثال: أ ب ج).
  final String plateLetters;
  /// العمالة/الجهة (مثال: 6 أو فاس).
  final String platePrefecture;
  /// الكاج المحفوظ (none = بدون).
  final PlateCage cage;
  /// هل تتضمّن العملية خدمة التركيب؟
  final bool installation;

  const PlateJob({
    required this.uuid,
    required this.date,
    required this.customerName,
    required this.cin,
    required this.plateNo,
    required this.quality,
    required this.total,
    required this.paid,
    required this.remaining,
    required this.status,
    this.notes,
    required this.createdAt,
    required this.updatedAt,
    this.vehicle = PlateVehicle.car,
    this.plateDigits = '',
    this.plateLetters = '',
    this.platePrefecture = '',
    this.cage = PlateCage.none,
    this.installation = false,
  });

  /// الأرقام المعروضة: الحقل الصريح، وإلا أول مجموعة أرقام من رقم اللوحة.
  String get digitsText {
    if (plateDigits.trim().isNotEmpty) return plateDigits.trim();
    final m = RegExp(r'\d+').firstMatch(plateNo);
    return m?.group(0) ?? plateNo;
  }

  /// العمالة المعروضة: الحقل الصريح، وإلا آخر مجموعة أرقام في رقم اللوحة.
  String get prefectureText {
    if (platePrefecture.trim().isNotEmpty) return platePrefecture.trim();
    final runs = RegExp(r'\d+').allMatches(plateNo).map((m) => m.group(0)!).toList();
    return runs.length > 1 ? runs.last : '';
  }

  String get lettersText => plateLetters.trim();

  factory PlateJob.fromRow(Map<String, Object?> row) {
    final total = ((row['total'] as num?) ?? 0).toDouble();
    final paid = ((row['paid'] as num?) ?? 0).toDouble();
    return PlateJob(
      uuid: row['uuid'] as String? ?? '',
      date: row['date'] as String? ?? '',
      customerName: row['customer_name'] as String? ?? '',
      cin: row['cin'] as String? ?? '',
      plateNo: row['plate_no'] as String? ?? '',
      quality: PlateQuality.parse(row['quality']) ?? PlateQuality.frenchLayer,
      total: total,
      paid: paid,
      remaining: _round2(total - paid),
      status: PlatePayStatus.parse(row['status']) ?? PlatePayStatus.compute(total: total, paid: paid),
      notes: row['notes'] as String?,
      createdAt: row['created_at'] as String? ?? '',
      updatedAt: row['updated_at'] as String? ?? '',
      vehicle: PlateVehicle.parse(row['vehicle_type']),
      plateDigits: row['plate_digits'] as String? ?? '',
      plateLetters: row['plate_letters'] as String? ?? '',
      platePrefecture: row['plate_prefecture'] as String? ?? '',
      cage: PlateCage.parse(row['cage']),
      installation: ((row['installation'] as num?) ?? 0) != 0,
    );
  }
}

class PlatePayment {
  final String uuid;
  final String jobUuid;
  final String date;
  final double amount;
  final String? note;
  final String createdAt;

  const PlatePayment({
    required this.uuid,
    required this.jobUuid,
    required this.date,
    required this.amount,
    this.note,
    required this.createdAt,
  });

  factory PlatePayment.fromRow(Map<String, Object?> row) => PlatePayment(
        uuid: row['uuid'] as String? ?? '',
        jobUuid: row['job_uuid'] as String? ?? '',
        date: row['date'] as String? ?? '',
        amount: ((row['amount'] as num?) ?? 0).toDouble(),
        note: row['note'] as String?,
        createdAt: row['created_at'] as String? ?? '',
      );
}

/// مدخلات العملية (نموذج الإضافة/التعديل).
class PlateJobDraft {
  final String date;
  final String customerName;
  final String cin;

  /// النص المعروض لرقم اللوحة (يُبنى تلقائياً من الأرقام/العمالة إن تُرك فارغاً).
  final String plateNo;
  final PlateQuality quality;
  final double total;
  final double paid;
  final String? notes;

  /// نوع المركبة ومعطيات اللوحة.
  final PlateVehicle vehicle;
  final String plateDigits;
  final String plateLetters;
  final String platePrefecture;
  final PlateCage cage;
  final bool installation;

  const PlateJobDraft({
    required this.date,
    required this.customerName,
    required this.cin,
    required this.plateNo,
    required this.quality,
    required this.total,
    required this.paid,
    this.notes,
    this.vehicle = PlateVehicle.car,
    this.plateDigits = '',
    this.plateLetters = '',
    this.platePrefecture = '',
    this.cage = PlateCage.none,
    this.installation = false,
  });

  /// رقم اللوحة الموحّد المعروض والمحفوظ: «الأرقام | العمالة» أو الحروف بينهما.
  String get composedPlateNo {
    final d = plateDigits.trim();
    if (d.isEmpty) return plateNo.trim();
    final parts = <String>[d];
    if (plateLetters.trim().isNotEmpty) parts.add(plateLetters.trim());
    if (platePrefecture.trim().isNotEmpty) parts.add(platePrefecture.trim());
    return parts.join(' | ');
  }
}

class PlateStats {
  final int count;
  final double totalSales;
  final double totalPaid;
  final double totalRemaining;

  const PlateStats({
    required this.count,
    required this.totalSales,
    required this.totalPaid,
    required this.totalRemaining,
  });

  static const PlateStats empty = PlateStats(
    count: 0,
    totalSales: 0,
    totalPaid: 0,
    totalRemaining: 0,
  );
}

double _round2(double v) => (v * 100).roundToDouble() / 100;

class PlatesRepository {
  PlatesRepository(this.service, {this.ownerUid, this.recorder});

  final DatabaseService service;

  /// هوية المالك الموثّقة من الخادم. فارغة ⇒ لا وصول إطلاقاً.
  final String? ownerUid;
  final OpRecorder? recorder;

  static const String entityJobs = 'plate_jobs';
  static const String entityPayments = 'plate_payments';

  void _requireOwner() {
    if (ownerUid == null || ownerUid!.isEmpty) {
      throw const OwnerDeniedException('لوحة الترقيم خاصّة بمالك التطبيق فقط');
    }
  }

  OpRecorder get _rec => recorder ?? OpRecorder();

  // ---------------- قراءة ----------------

  Future<List<PlateJob>> list({
    String query = '',
    String? from,
    String? to,
    PlatePayStatus? status,
    PlateQuality? quality,
    int limit = 200,
  }) async {
    _requireOwner();
    final db = await service.database;
    final where = <String>['owner_uid = ?'];
    final args = <Object?>[ownerUid];
    final q = query.trim();
    if (q.isNotEmpty) {
      where.add('(customer_name LIKE ? OR cin LIKE ? OR plate_no LIKE ?)');
      args.addAll(<Object?>['%$q%', '%$q%', '%$q%']);
    }
    if (from != null && from.isNotEmpty) {
      where.add('date >= ?');
      args.add(from);
    }
    if (to != null && to.isNotEmpty) {
      where.add('date <= ?');
      args.add(to);
    }
    if (status != null) {
      where.add('status = ?');
      args.add(status.name);
    }
    if (quality != null) {
      where.add('quality = ?');
      args.add(quality.name);
    }
    final rows = await db.query(
      'plate_jobs',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, created_at DESC',
      limit: limit,
    );
    return rows.map(PlateJob.fromRow).toList(growable: false);
  }

  Future<PlateJob?> get(String uuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_jobs',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : PlateJob.fromRow(rows.first);
  }

  Future<List<PlatePayment>> payments(String jobUuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_payments',
      where: 'job_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
      orderBy: 'date ASC, created_at ASC',
    );
    return rows.map(PlatePayment.fromRow).toList(growable: false);
  }

  Future<PlateStats> stats({String? from, String? to}) async {
    _requireOwner();
    final db = await service.database;
    final where = <String>['owner_uid = ?'];
    final args = <Object?>[ownerUid];
    if (from != null && from.isNotEmpty) {
      where.add('date >= ?');
      args.add(from);
    }
    if (to != null && to.isNotEmpty) {
      where.add('date <= ?');
      args.add(to);
    }
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c, COALESCE(SUM(total),0) AS t, '
      'COALESCE(SUM(paid),0) AS p, COALESCE(SUM(remaining),0) AS r '
      'FROM plate_jobs WHERE ${where.join(' AND ')}',
      args,
    );
    if (rows.isEmpty) return PlateStats.empty;
    final r = rows.first;
    return PlateStats(
      count: ((r['c'] as num?) ?? 0).toInt(),
      totalSales: _round2(((r['t'] as num?) ?? 0).toDouble()),
      totalPaid: _round2(((r['p'] as num?) ?? 0).toDouble()),
      totalRemaining: _round2(((r['r'] as num?) ?? 0).toDouble()),
    );
  }

  // ---------------- كتابة ----------------

  void _validate(PlateJobDraft d) {
    if (d.customerName.trim().isEmpty) {
      throw const HesabatiException('اسم الزبون مطلوب');
    }
    if (d.plateDigits.trim().isEmpty && d.plateNo.trim().isEmpty) {
      throw const HesabatiException('أرقام اللوحة مطلوبة');
    }
    if (d.date.trim().isEmpty) {
      throw const HesabatiException('تاريخ العملية مطلوب');
    }
    if (!d.total.isFinite || d.total < 0) {
      throw const HesabatiException('الثمن الإجمالي لا يمكن أن يكون سالباً');
    }
    if (!d.paid.isFinite || d.paid < 0) {
      throw const HesabatiException('المبلغ المدفوع لا يمكن أن يكون سالباً');
    }
    if (d.paid > d.total + 0.005) {
      throw const HesabatiException('المبلغ المدفوع لا يمكن أن يتجاوز الثمن الإجمالي');
    }
  }

  Map<String, Object?> _jobRow({
    required String uuid,
    required PlateJobDraft d,
    required double paid,
    required String now,
    String? createdAt,
  }) {
    final total = _round2(d.total);
    final p = _round2(paid);
    final status = PlatePayStatus.compute(total: total, paid: p);
    return <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'date': d.date,
      'customer_name': d.customerName.trim(),
      'cin': d.cin.trim(),
      'plate_no': d.composedPlateNo,
      'vehicle_type': d.vehicle.name,
      'plate_digits': d.plateDigits.trim(),
      'plate_letters': d.plateLetters.trim(),
      'plate_prefecture': d.platePrefecture.trim(),
      'cage': d.cage.name,
      'installation': d.installation ? 1 : 0,
      'quality': d.quality.name,
      'total': total,
      'paid': p,
      'remaining': _round2(total - p),
      'status': status.name,
      'notes': (d.notes == null || d.notes!.trim().isEmpty) ? null : d.notes!.trim(),
      'created_at': createdAt ?? now,
      'updated_at': now,
    };
  }

  /// إضافة عملية جديدة — مع دفعة أولى إن كان المدفوع > 0.
  Future<String> createJob(PlateJobDraft draft) async {
    _requireOwner();
    _validate(draft);
    final db = await service.database;
    final uuid = uuidV4();
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      await txn.insert(
        'plate_jobs',
        _jobRow(uuid: uuid, d: draft, paid: draft.paid, now: now),
      );
      if (draft.paid > 0) {
        await _insertPayment(
          txn,
          jobUuid: uuid,
          date: draft.date,
          amount: _round2(draft.paid),
          note: 'دفعة أولى',
          now: now,
        );
      }
      await service.audit(txn, 'plate_jobs', 'create', draft.plateNo);
      await _rec.record(
        txn,
        entity: entityJobs,
        entityKey: uuid,
        type: OpType.insert,
        after: _jobRow(uuid: uuid, d: draft, paid: draft.paid, now: now),
      );
    });
    return uuid;
  }

  /// تعديل عملية — يعيد مطابقة المدفوع مع سجل الأداءات (بلا مبالغ سالبة).
  Future<void> updateJob(String uuid, PlateJobDraft draft) async {
    _requireOwner();
    _validate(draft);
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final existing = await txn.query(
        'plate_jobs',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
        limit: 1,
      );
      if (existing.isEmpty) {
        throw const HesabatiException('العملية غير موجودة');
      }
      final before = existing.first;
      await _reconcilePaid(txn, jobUuid: uuid, target: _round2(draft.paid), now: now);
      final paid = await _paidSum(txn, uuid);
      final row = _jobRow(
        uuid: uuid,
        d: draft,
        paid: paid,
        now: now,
        createdAt: before['created_at'] as String?,
      );
      await txn.update('plate_jobs', row,
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await service.audit(txn, 'plate_jobs', 'update', draft.plateNo);
      await _rec.record(
        txn,
        entity: entityJobs,
        entityKey: uuid,
        type: OpType.update,
        before: before,
        after: row,
      );
    });
  }

  /// حذف العملية مع تأكيد من الواجهة — يحذف أداءاتها في نفس المعاملة.
  Future<void> deleteJob(String uuid) async {
    _requireOwner();
    final db = await service.database;
    await db.transaction((txn) async {
      final existing = await txn.query(
        'plate_jobs',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
        limit: 1,
      );
      if (existing.isEmpty) return;
      final pays = await txn.query(
        'plate_payments',
        where: 'job_uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
      );
      for (final p in pays) {
        await txn.delete('plate_payments',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[p['uuid'], ownerUid]);
        await _rec.record(
          txn,
          entity: entityPayments,
          entityKey: p['uuid'] as String,
          type: OpType.delete,
          before: p,
        );
      }
      await txn.delete('plate_jobs',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await service.audit(txn, 'plate_jobs', 'delete', existing.first['plate_no'] as String?);
      await _rec.record(
        txn,
        entity: entityJobs,
        entityKey: uuid,
        type: OpType.delete,
        before: existing.first,
      );
    });
  }

  /// إضافة دفعة (سجل الأداءات) — لا تتجاوز الإجمالي.
  Future<void> addPayment({
    required String jobUuid,
    required double amount,
    required String date,
    String? note,
  }) async {
    _requireOwner();
    if (!amount.isFinite || amount <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من صفر');
    }
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final job = await txn.query(
        'plate_jobs',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[jobUuid, ownerUid],
        limit: 1,
      );
      if (job.isEmpty) throw const HesabatiException('العملية غير موجودة');
      final total = ((job.first['total'] as num?) ?? 0).toDouble();
      final paid = await _paidSum(txn, jobUuid);
      if (_round2(paid + amount) > total + 0.005) {
        throw HesabatiException(
          'المبلغ المدفوع سيتجاوز الثمن الإجمالي (المتبقي ${_round2(total - paid).toStringAsFixed(2)} DH)',
        );
      }
      await _insertPayment(txn, jobUuid: jobUuid, date: date, amount: _round2(amount), note: note, now: now);
      await _refreshJobPaid(txn, jobUuid, now);
      final after = await _jobById(txn, jobUuid);
      await service.audit(txn, 'plate_payments', 'create', jobUuid);
      if (after != null) {
        await _rec.record(
          txn,
          entity: entityJobs,
          entityKey: jobUuid,
          type: OpType.update,
          before: job.first,
          after: after,
        );
      }
    });
  }

  /// حذف دفعة — يعيد حساب المدفوع والحالة.
  Future<void> deletePayment(String paymentUuid) async {
    _requireOwner();
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final rows = await txn.query(
        'plate_payments',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[paymentUuid, ownerUid],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final payment = rows.first;
      final jobUuid = payment['job_uuid'] as String;
      final before = await _jobById(txn, jobUuid);
      await txn.delete('plate_payments',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[paymentUuid, ownerUid]);
      await _rec.record(
        txn,
        entity: entityPayments,
        entityKey: paymentUuid,
        type: OpType.delete,
        before: payment,
      );
      await _refreshJobPaid(txn, jobUuid, now);
      final after = await _jobById(txn, jobUuid);
      await service.audit(txn, 'plate_payments', 'delete', jobUuid);
      if (before != null && after != null) {
        await _rec.record(
          txn,
          entity: entityJobs,
          entityKey: jobUuid,
          type: OpType.update,
          before: before,
          after: after,
        );
      }
    });
  }

  // ---------------- مساعدات داخلية ----------------

  Future<Map<String, Object?>?> _jobById(DatabaseExecutor txn, String uuid) async {
    final rows = await txn.query(
      'plate_jobs',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<double> _paidSum(DatabaseExecutor txn, String jobUuid) async {
    final rows = await txn.rawQuery(
      'SELECT COALESCE(SUM(amount),0) AS s FROM plate_payments WHERE job_uuid = ? AND owner_uid = ?',
      <Object?>[jobUuid, ownerUid],
    );
    return _round2(rows.isEmpty ? 0 : ((rows.first['s'] as num?) ?? 0).toDouble());
  }

  Future<void> _insertPayment(
    DatabaseExecutor txn, {
    required String jobUuid,
    required String date,
    required double amount,
    required String now,
    String? note,
  }) async {
    final uuid = uuidV4();
    final row = <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'job_uuid': jobUuid,
      'date': date,
      'amount': amount,
      'note': (note == null || note.trim().isEmpty) ? null : note.trim(),
      'created_at': now,
    };
    await txn.insert('plate_payments', row);
    await _rec.record(
      txn,
      entity: entityPayments,
      entityKey: uuid,
      type: OpType.insert,
      after: row,
    );
  }

  /// يُعيد المدفوع إلى [target] بلا مبالغ سالبة:
  ///  * زيادة ⇒ دفعة تسوية.
  ///  * نقص ⇒ تقليص أحدث الدفعات ثم حذف ما صفر منها.
  Future<void> _reconcilePaid(
    DatabaseExecutor txn, {
    required String jobUuid,
    required double target,
    required String now,
  }) async {
    var current = await _paidSum(txn, jobUuid);
    final diff = _round2(target - current);
    if (diff.abs() < 0.005) return;

    if (diff > 0) {
      await _insertPayment(
        txn,
        jobUuid: jobUuid,
        date: now.substring(0, 10),
        amount: diff,
        note: 'تسوية المدفوع',
        now: now,
      );
      return;
    }

    var toRemove = -diff;
    final pays = await txn.query(
      'plate_payments',
      where: 'job_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
      orderBy: 'date DESC, created_at DESC',
    );
    for (final p in pays) {
      if (toRemove <= 0.004) break;
      final amount = ((p['amount'] as num?) ?? 0).toDouble();
      final uuid = p['uuid'] as String;
      if (amount <= toRemove + 0.004) {
        toRemove = _round2(toRemove - amount);
        await txn.delete('plate_payments',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
        await _rec.record(
          txn,
          entity: entityPayments,
          entityKey: uuid,
          type: OpType.delete,
          before: p,
        );
      } else {
        final updated = Map<String, Object?>.from(p)..['amount'] = _round2(amount - toRemove);
        await txn.update('plate_payments', <String, Object?>{'amount': updated['amount']},
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
        await _rec.record(
          txn,
          entity: entityPayments,
          entityKey: uuid,
          type: OpType.update,
          before: p,
          after: updated,
        );
        toRemove = 0;
      }
    }
    current = await _paidSum(txn, jobUuid);
  }

  Future<void> _refreshJobPaid(DatabaseExecutor txn, String jobUuid, String now) async {
    final job = await _jobById(txn, jobUuid);
    if (job == null) return;
    final total = ((job['total'] as num?) ?? 0).toDouble();
    final paid = await _paidSum(txn, jobUuid);
    final status = PlatePayStatus.compute(total: total, paid: paid);
    await txn.update(
      'plate_jobs',
      <String, Object?>{
        'paid': paid,
        'remaining': _round2(total - paid),
        'status': status.name,
        'updated_at': now,
      },
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
    );
  }
}
