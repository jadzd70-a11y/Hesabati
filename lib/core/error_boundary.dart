import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// حدود الأخطاء العامة — تُمنع الشاشة الرمادية الصامتة:
///
/// - كل خطأ في بناء واجهة يُعرض كشاشة عربية مفهومة بدل مربع رمادي فارغ.
/// - كل خطأ غير ملتقط (Zone) يُسجَّل في ملف سجل محلي محدود الحجم، بلا أي سرّ
///   وبلا أي مبلغ.
/// - لا يُفشل أي خطأ في التسجيل عملية الإقلاع نفسها: التطبيق يعمل دائماً.
class ErrorBoundary {
  ErrorBoundary._();

  /// أقصى حجم لملف السجل: ما بعده يُقصّ النصف الأقدم.
  static const int maxLogBytes = 64 * 1024;

  static Directory? _dirOverride;
  static File? _logFile;

  /// مسار سجل مخصص (يُستخدم في الاختبارات، ويُثبَّت مرة واحدة).
  static set logDirectory(Directory? dir) {
    _dirOverride = dir;
    _logFile = dir == null ? null : File(p.join(dir.path, 'crash.log'));
  }

  /// مسار السجل الحالي — للاختبار والتشخيص.
  static String? get logPath => _logFile?.path;

  /// يُثبّت المعالجات العامة. لا يرمي أبداً.
  static Future<void> install({Directory? logDir}) async {
    if (logDir != null) {
      logDirectory = logDir;
    } else if (_logFile == null) {
      try {
        final support = await getApplicationSupportDirectory();
        final dir = Directory(p.join(support.path, 'logs'));
        if (!await dir.exists()) await dir.create(recursive: true);
        logDirectory = dir;
      } catch (_) {
        // بلا مسار: يبقى العرض المفهوم للأخطاء، والتسجيل معطّل.
        _logFile = null;
      }
    }

    FlutterError.onError = (details) {
      record(
        details.exception,
        details.stack ?? StackTrace.current,
        context: details.context?.toDescription() ?? details.library,
      );
      FlutterError.presentError(details);
    };
    ErrorWidget.builder = buildErrorWidget;
  }

  /// واجهة الخطأ التي تحلّ محل المربّع الرمادي.
  static Widget buildErrorWidget(FlutterErrorDetails details) =>
      AppErrorScreen(message: details.exceptionAsString());

  /// يكتب سطراً في السجل (بلا كلمات مرور ولا مفاتيح ولا مبالغ).
  static Future<void> record(
    Object error,
    StackTrace stack, {
    String? context,
  }) async {
    if (kDebugMode) {
      debugPrint('Hesabati error [${context ?? '-'}]: $error');
    }
    final file = _logFile;
    if (file == null) return;
    try {
      final head = stack
          .toString()
          .split('\n')
          .take(10)
          .join('\n');
      final line = '${DateTime.now().toIso8601String()}\t'
          '${context ?? '-'}\t$error\n$head\n';
      await file.writeAsString(line, mode: FileMode.append, flush: true);
      final length = await file.length();
      if (length > maxLogBytes) {
        final text = await file.readAsString();
        final cut = text.length - (maxLogBytes ~/ 2);
        await file.writeAsString(
          cut > 0 ? text.substring(cut) : text,
          flush: true,
        );
      }
    } catch (_) {
      // التسجيل لا يُفشل التطبيق أبداً.
    }
  }
}

/// شاشة خطأ عربية عامة: تُطمئن على البيانات، وتعطي خطوة عملية واحدة.
class AppErrorScreen extends StatelessWidget {
  const AppErrorScreen({super.key, required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        color: const Color(0xFFFBF7EF),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(
                  Icons.error_outline_rounded,
                  size: 44,
                  color: Color(0xFF9A5B2E),
                ),
                const SizedBox(height: 12),
                const Text(
                  'حدث خطأ غير متوقع',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                const Text(
                  'بياناتك المالية محفوظة ولم تُمسّ. '
                  'جرّب التنقّل من جديد؛ وإن تكرّر الخطأ أعد تشغيل التطبيق.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF0E7D8),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF6B5A45),
                    ),
                  ),
                ),
                if (onRetry != null) ...<Widget>[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: onRetry,
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
