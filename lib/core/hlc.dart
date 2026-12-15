/// ساعة منطقية هجينة (Hybrid Logical Clock).
///
/// الغرض: ترتيب **حتمي** للعمليات بين الأجهزة بلا اعتماد على ساعة واحدة.
/// ليست "الوقت الحقيقي" ولا تدّعي ذلك: عند رجوع ساعة الجهاز للخلف لا نكذب،
/// بل نحافظ على التزايد ونرفع علم `clockSuspect` ليُعرض للمستخدم.
library;

import 'dart:math' as math;

/// قيمة زمنية واحدة: زمن فعلي + عدّاد + هوية الجهاز.
class Hlc implements Comparable<Hlc> {
  final int physicalMs;
  final int counter;
  final String deviceId;

  const Hlc(this.physicalMs, this.counter, this.deviceId);

  static const int maxCounter = 999999;

  /// ترميز نصي **قابل للترتيب معجمياً** بنفس ترتيب [compareTo].
  String encode() =>
      '${physicalMs.toString().padLeft(13, '0')}:'
      '${counter.toString().padLeft(6, '0')}:$deviceId';

  static Hlc decode(String value) {
    final parts = value.split(':');
    if (parts.length < 3) {
      return Hlc(0, 0, '');
    }
    final device = parts.sublist(2).join(':');
    return Hlc(
      int.tryParse(parts[0]) ?? 0,
      int.tryParse(parts[1]) ?? 0,
      device,
    );
  }

  @override
  int compareTo(Hlc other) {
    final byPhysical = physicalMs.compareTo(other.physicalMs);
    if (byPhysical != 0) return byPhysical;
    final byCounter = counter.compareTo(other.counter);
    if (byCounter != 0) return byCounter;
    return deviceId.compareTo(other.deviceId);
  }

  @override
  bool operator ==(Object other) =>
      other is Hlc &&
      other.physicalMs == physicalMs &&
      other.counter == counter &&
      other.deviceId == deviceId;

  @override
  int get hashCode => Object.hash(physicalMs, counter, deviceId);

  @override
  String toString() => encode();
}

/// مولّد القيم الزمنية لجهاز واحد.
class HlcClock {
  HlcClock({required this.deviceId, Hlc? initial})
      : _last = initial ?? Hlc(0, 0, deviceId);

  final String deviceId;
  Hlc _last;
  bool _suspect = false;

  Hlc get last => _last;

  /// صحيح إذا رُصد رجوع في ساعة الجهاز (أو تقدّم مبالغ فيه من جهاز آخر).
  bool get clockSuspect => _suspect;

  /// قيمة جديدة مضمونة التزايد بالنسبة لكل ما صدر من هذا الجهاز.
  Hlc next({DateTime? wallClock}) {
    final nowMs = (wallClock ?? DateTime.now()).millisecondsSinceEpoch;
    if (nowMs > _last.physicalMs) {
      _last = Hlc(nowMs, 0, deviceId);
      return _last;
    }
    // الساعة لم تتقدم (أو رجعت) — نحافظ على التزايد بالعدّاد.
    if (nowMs < _last.physicalMs) {
      _suspect = true;
    }
    if (_last.counter >= Hlc.maxCounter) {
      _last = Hlc(_last.physicalMs + 1, 0, deviceId);
    } else {
      _last = Hlc(_last.physicalMs, _last.counter + 1, deviceId);
    }
    return _last;
  }

  /// استيعاب قيمة موجودة (من جهاز آخر أو من سجل هذا الجهاز بعد إعادة تشغيل):
  /// نضمن أن ما سيصدر لاحقاً أكبر منها.
  ///
  /// [wallClock] للتشخيص والاختبار فقط؛ الإنتاج يقرأ ساعة الجهاز.
  Hlc observe(Hlc remote, {DateTime? wallClock}) {
    final nowMs = (wallClock ?? DateTime.now()).millisecondsSinceEpoch;
    final physical = math.max(nowMs, math.max(_last.physicalMs, remote.physicalMs));
    if (remote.physicalMs > nowMs + _skewToleranceMs) {
      // جهاز آخر يسبقنا بفارق كبير — نرصد ولا نعتمد.
      _suspect = true;
    }
    final int counter;
    if (physical > _last.physicalMs && physical > remote.physicalMs) {
      counter = 0;
    } else if (physical == _last.physicalMs && physical == remote.physicalMs) {
      counter = math.max(_last.counter, remote.counter) + 1;
    } else if (physical == _last.physicalMs) {
      counter = _last.counter + 1;
    } else {
      counter = remote.counter + 1;
    }
    _last = Hlc(physical, counter, deviceId);
    return _last;
  }

  /// تسامح مع فارق الساعات بين الأجهزة قبل اعتباره شاذاً (5 دقائق).
  static const int _skewToleranceMs = 5 * 60 * 1000;
}
