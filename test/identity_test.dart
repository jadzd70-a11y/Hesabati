import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/sync/identity.dart';

void main() {
  group('هوية السحابة المشتقة من الهاتف', () {
    test('البصمة ثابتة لنفس الرقم على أي جهاز', () {
      final a = CloudIdentity.phoneHash('0612345678');
      final b = CloudIdentity.phoneHash('06 12 34 56 78');
      final c = CloudIdentity.phoneHash('06-12-34-56-78');
      expect(a, b);
      expect(a, c);
      expect(a.length, CloudIdentity.hashChars);
    });

    // قيد معروف وموثّق: لا تطبيع للبادئة الدولية (`+212…` يعطي بصمة مختلفة).
    // إصلاحه يحتاج سياسة دولة واحدة معتمدة — غير مطبّقة الآن.
    test('قيد معروف: البادئة الدولية لا تُطبَّع (سلوك مسجّل لا نجاح)', () {
      expect(
        CloudIdentity.phoneHash('+212612345678'),
        isNot(CloudIdentity.phoneHash('0612345678')),
        reason: 'إن تغيّر هذا فالتطبيع أُضيف — حدّث الاختبار والوثيقة',
      );
    });

    test('أرقام مختلفة ⇒ بصمات مختلفة', () {
      final hashes = <String>{
        for (final phone in <String>['0612345678', '0612345679', '0712345678'])
          CloudIdentity.phoneHash(phone),
      };
      expect(hashes, hasLength(3));
    });

    test('لا يتسرّب الرقم في معرّف الدخول', () {
      const phone = '0612345678';
      final key = Keyring.generateRecoveryKey().$1;
      final email = CloudIdentity.loginEmail(phone, key);
      expect(email.contains(phone), isFalse);
      expect(email.contains('0612'), isFalse);
      expect(email.endsWith('@${CloudIdentity.loginDomain}'), isTrue);
      expect(CloudIdentity.isDerivedEmail(email), isTrue);
      expect(CloudIdentity.isDerivedEmail('someone@gmail.com'), isFalse);
    });

    test('الرقم الفارغ مرفوض', () {
      expect(() => CloudIdentity.phoneHash('abc'), throwsArgumentError);
    });

    test('معرّف الدخول يتطلب مفتاح الاسترجاع — لا يُحسب من الرقم وحده', () {
      const phone = '0612345678';
      final keyA = Keyring.generateRecoveryKey().$1;
      final keyB = Keyring.generateRecoveryKey().$1;

      final emailA = CloudIdentity.loginEmail(phone, keyA);
      final emailA2 = CloudIdentity.loginEmail(phone, keyA);
      final emailB = CloudIdentity.loginEmail(phone, keyB);

      expect(emailA, emailA2, reason: 'نفس الرقم + نفس المفتاح ⇒ نفس المعرّف');
      expect(emailA, isNot(emailB), reason: 'بلا المفتاح لا يمكن حساب المعرّف');
      expect(
        () => CloudIdentity.loginEmail(phone, 'XXXX-XXXX'),
        throwsArgumentError,
      );
    });

    test('اعتماد الخادم حتمي ومختلف عن مفتاح الاسترجاع', () {
      final key = Keyring.generateRecoveryKey().$1;
      final first = CloudIdentity.loginPasswordFromRecovery(key, iterations: 1000);
      final second = CloudIdentity.loginPasswordFromRecovery(key, iterations: 1000);

      expect(first, second, reason: 'نفس المفتاح يجب أن يعطي نفس الاعتماد');
      // Base64URL يشمل '-' و'_' بطبيعته؛ الشرط الصحيح أنه لا يخرج عن الأبجدية.
      expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(first), isTrue);
      expect(first.length, greaterThan(40), reason: '256 بت مشفّرة Base64URL');
      expect(first, isNot(key), reason: 'الاعتماد ليس المفتاح نفسه');
      for (var i = 0; i < 20; i++) {
        final k = Keyring.generateRecoveryKey().$1;
        final cred = CloudIdentity.loginPasswordFromRecovery(k, iterations: 1000);
        expect(cred, isNot(k), reason: 'لا يتكرر المفتاح الخام كاعتماد (تكرار $i)');
        expect(cred.length, greaterThan(40));
        expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(cred), isTrue);
        expect(k.replaceAll('-', '').contains(cred), isFalse);
      }

      final other = Keyring.generateRecoveryKey().$1;
      expect(CloudIdentity.loginPasswordFromRecovery(other, iterations: 1000), isNot(first));
    });

    test('مفتاح استرجاع غير صالح يرمي فوراً', () {
      expect(
        () => CloudIdentity.loginPasswordFromRecovery('XXXX-XXXX', iterations: 1000),
        throwsArgumentError,
      );
    });

    test('عدد التكرارات يؤثر على الخرج (لا خلط بين النطاقات)', () {
      final key = Keyring.generateRecoveryKey().$1;
      final low = CloudIdentity.loginPasswordFromRecovery(key, iterations: 1000);
      final high = CloudIdentity.loginPasswordFromRecovery(key, iterations: 2000);
      expect(low, isNot(high));
    });
  });
}
