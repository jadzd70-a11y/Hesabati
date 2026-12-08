import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/sync/identity.dart';

void main() {
  group('هوية السحابة المشتقة من الهاتف', () {
    test('البصمة ثابتة لنفس الرقم على أي جهاز', () {
      final a = CloudIdentity.phoneHash('0612345678');
      final b = CloudIdentity.phoneHash('06 12 34 56 78');
      final c = CloudIdentity.phoneHash('+212612345678'.substring(3));
      expect(a, b);
      expect(a, c);
      expect(a.length, CloudIdentity.hashChars);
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
      final email = CloudIdentity.loginEmail(phone);
      expect(email.contains(phone), isFalse);
      expect(email.contains('0612'), isFalse);
      expect(email.endsWith('@${CloudIdentity.loginDomain}'), isTrue);
      expect(CloudIdentity.isDerivedEmail(email), isTrue);
      expect(CloudIdentity.isDerivedEmail('someone@gmail.com'), isFalse);
    });

    test('الرقم الفارغ مرفوض', () {
      expect(() => CloudIdentity.phoneHash('abc'), throwsArgumentError);
    });

    test('اعتماد الخادم حتمي ومختلف عن مفتاح الاسترجاع', () {
      final key = Keyring.generateRecoveryKey().$1;
      final first = CloudIdentity.loginPasswordFromRecovery(key, iterations: 1000);
      final second = CloudIdentity.loginPasswordFromRecovery(key, iterations: 1000);

      expect(first, second, reason: 'نفس المفتاح يجب أن يعطي نفس الاعتماد');
      expect(first, isNot(contains('-')));
      expect(first.length, greaterThan(40), reason: '256 بت مشفّرة Base64URL');
      expect(key.replaceAll('-', '').contains(first), isFalse);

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
