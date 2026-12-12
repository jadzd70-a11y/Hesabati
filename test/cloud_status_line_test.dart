import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/cloud_state.dart';

/// يثبت — بلا واجهة ولا خادم — أن كلمة «متزامن» لا تظهر إلا حين يجوز ذلك:
/// حالة `cloudReady` + قائمة انتظار **مقروءة فعلياً** + عددها صفر.
void main() {
  test('محلي فقط: لا سطر مزامنة إطلاقاً، حتى لو كانت القائمة فارغة', () {
    expect(CloudStatusLine.of(state: CloudState.localOnly, pendingOps: 0), isNull);
    expect(CloudStatusLine.of(state: CloudState.localOnly, pendingOps: 5), isNull);
    expect(CloudStatusLine.of(state: CloudState.localOnly, pendingOps: null), isNull);
  });

  test('بانتظار حفظ المفتاح: لا ادّعاء تزامن', () {
    expect(CloudStatusLine.of(state: CloudState.cloudSetupPending, pendingOps: 0), isNull);
  });

  test('جاهز لكن القائمة لم تُقرأ: «غير معروفة» لا «متزامن»', () {
    expect(CloudStatusLine.of(state: CloudState.cloudReady, pendingOps: null),
        CloudStatusLine.unknown);
  });

  test('جاهز والقائمة صفر: «متزامن»', () {
    expect(CloudStatusLine.of(state: CloudState.cloudReady, pendingOps: 0),
        'الحالة: متزامن');
  });

  test('جاهز وهناك عمليات معلّقة: العدد الحقيقي يُعرض', () {
    expect(CloudStatusLine.of(state: CloudState.cloudReady, pendingOps: 3),
        'الحالة: 3 عملية بانتظار الإرسال');
  });

  test('لا توجد أي حالة أخرى تُنتج كلمة «متزامن»', () {
    for (final state in CloudState.values) {
      for (final pending in <int?>[null, 0, 1, 42]) {
        final line = CloudStatusLine.of(state: state, pendingOps: pending);
        if (line != null && line.contains('متزامن')) {
          expect(state, CloudState.cloudReady, reason: 'حالة غير جاهزة ادّعت التزامن');
          expect(pending, 0, reason: 'قائمة غير فارغة ادّعت التزامن');
        }
      }
    }
  });
}
