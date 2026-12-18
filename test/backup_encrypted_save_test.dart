import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_crypto.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/backup_export_service.dart';
import 'package:hesabati/ui/backup/backup_options_sheet.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R40-ب — كل مدخل للنسخ الاحتياطي يسأل عن كلمة المرور، والنسخة المشفّرة
/// التي يُنتجها التطبيق فعلاً تحمل امتداد `.hsbenc` وتُسترجع بكلمة المرور.
class _FakePlatform implements BackupExportPlatform {
  _FakePlatform(this.destDir);
  final Directory destDir;
  String? lastName;
  String? lastBytesPath;

  @override
  Future<SafSaveResult> saveDocumentAs({
    required String sourcePath,
    required String suggestedName,
    required String mimeType,
  }) async {
    await destDir.create(recursive: true);
    final dest = p.join(destDir.path, suggestedName);
    await File(sourcePath).copy(dest);
    lastName = suggestedName;
    lastBytesPath = dest;
    return SafSaveResult.saved(
      uri: 'content://test/$suggestedName',
      displayName: suggestedName,
      bytesWritten: await File(dest).length(),
    );
  }

  @override
  Future<bool> shareBackupFile({
    required String sourcePath,
    required String subject,
    required String text,
  }) async =>
      true;
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('سؤال كلمة المرور يعيد النص عند التأكيد و null عند الإلغاء', (tester) async {
    String? answer;
    var asked = 0;

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                asked++;
                answer = await askBackupEncryptionPassword(ctx);
              },
              child: const Text('backup'),
            ),
          ),
        ),
      ),
    ));

    // تأكيد بكلمة مرور
    await tester.tap(find.text('backup'));
    await tester.pumpAndSettle();
    expect(find.text('تشفير النسخة الاحتياطية'), findsOneWidget);
    expect(asked, 1);
    await tester.enterText(find.byType(TextField), 'My-Pass-2026');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(answer, 'My-Pass-2026');

    // إلغاء
    await tester.tap(find.text('backup'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(answer, isNull);
  });

  test('الحفظ مع كلمة مرور ينتج ملف .hsbenc مشفّراً وقابلاً للاسترجاع', () async {
    final dir = await Directory.systemTemp.createTemp('hesabati_hsbenc_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final service = DatabaseService(p.join(dir.path, 'ledger.db'));
    addTearDown(service.close);
    final shop = ShopRepository(service);
    final ledger = LedgerRepository(service);
    await ledger.saveOpeningBalances(
      shop: 500,
      home: 50,
      bank: 0,
      startDate: '2026-12-01',
    );
    await shop.saveDay(
      date: '2026-12-18',
      lacisToday: 405,
      worker: 20,
      dailyProfit: 0,
    );
    await shop.saveCashToday(date: '2026-12-18', cashToday: 95);

    final phoneDir = Directory(p.join(dir.path, 'phone'));
    final platform = _FakePlatform(phoneDir);
    final svc = BackupExportService(
      databaseService: service,
      platform: platform,
      stagingDirProvider: () async => Directory(p.join(dir.path, 'staging')),
    );

    final outcome = await svc.saveBackupToPhone(
      BackupFileFormat.sqlite,
      encryptionPassword: 'My-Pass-2026',
    );

    expect(outcome.status, BackupExportStatus.saved);
    expect(outcome.fileName, endsWith('.hsbenc'), reason: 'الاسم يجب أن يكشف التشفير');
    expect(platform.lastName, endsWith('.hsbenc'));

    final saved = platform.lastBytesPath!;
    expect(await BackupCrypto.isEncryptedFile(saved), isTrue);
    final head = <int>[];
    await for (final chunk in File(saved).openRead(0, 16)) {
      head.addAll(chunk);
    }
    expect(head, isNot(equals(DatabaseService.sqliteMagicHeader)));
    expect(outcome.fileName.contains('.db'), isFalse);

    // لا يبقى ملف صريح في مجلد التجهيز
    final staging = Directory(p.join(dir.path, 'staging'));
    if (staging.existsSync()) {
      expect(staging.listSync(), isEmpty);
    }

    // قابل للاسترجاع على قاعدة منفصلة بكلمة المرور نفسها
    final dirB = await Directory.systemTemp.createTemp('hesabati_hsbenc_target_');
    final serviceB = DatabaseService(p.join(dirB.path, 'other.db'));
    addTearDown(() async {
      await serviceB.close();
      dirB.deleteSync(recursive: true);
    });
    final res = await BackupRepository(serviceB)
        .restoreFromFile(saved, password: 'My-Pass-2026');
    expect(res.source, 'sqlite');
    final dayB = await ShopRepository(serviceB).getDay('2026-12-18');
    expect(dayB.lacisToday, 405);
    expect(dayB.cashToday, 95);
    expect(await LedgerRepository(serviceB).homeBalance(), 145);
  });
}
