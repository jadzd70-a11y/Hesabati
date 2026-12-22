import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/error_boundary.dart';
import 'package:path/path.dart' as p;

/// حدود الأخطاء: لا شاشة رمادية صامتة، وتسجيل محلي محدود الحجم بلا أسرار.
void main() {
  late Directory dir;
  void Function(FlutterErrorDetails)? previousOnError;
  ErrorWidgetBuilder? previousBuilder;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_crash_');
    previousOnError = FlutterError.onError;
    previousBuilder = ErrorWidget.builder;
  });

  tearDown(() {
    FlutterError.onError = previousOnError;
    ErrorWidget.builder = previousBuilder!;
    ErrorBoundary.logDirectory = null;
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('شاشة الخطأ تُعرض بالعربية ولا ترمي', (tester) async {
    await tester.pumpWidget(const AppErrorScreen(message: 'boom-test'));
    expect(find.text('حدث خطأ غير متوقع'), findsOneWidget);
    expect(find.textContaining('boom-test'), findsOneWidget);
    expect(find.textContaining('بياناتك المالية محفوظة'), findsOneWidget);
  });

  testWidgets('زر إعادة المحاولة يعمل عند تمريره', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      AppErrorScreen(message: 'x', onRetry: () => taps++),
    );
    await tester.tap(find.text('إعادة المحاولة'));
    expect(taps, 1);
  });

  test('التسجيل يكتب ملفاً ويقصّ الحجم عند التجاوز', () async {
    await ErrorBoundary.install(logDir: dir);
    await ErrorBoundary.record(StateError('أول-خطأ'), StackTrace.current);

    final file = File(p.join(dir.path, 'crash.log'));
    expect(await file.exists(), isTrue);
    expect(await file.readAsString(), contains('أول-خطأ'));

    for (var i = 0; i < 400; i++) {
      await ErrorBoundary.record('صف-طويل-${'x' * 300}', StackTrace.current);
    }
    expect(
      await file.length(),
      lessThanOrEqualTo(ErrorBoundary.maxLogBytes + 4096),
      reason: 'السجل لا ينمو بلا حد',
    );
    expect(ErrorBoundary.logPath, file.path);
  });

  test('install لا يرمي ويثبّت الواجهة البديلة', () async {
    await ErrorBoundary.install(logDir: dir);
    final widget = ErrorBoundary.buildErrorWidget(
      FlutterErrorDetails(
        exception: Exception('rendering'),
        stack: StackTrace.current,
      ),
    );
    expect(widget, isA<AppErrorScreen>());
    expect((widget as AppErrorScreen).message, contains('rendering'));
  });

  test('record بلا سجل لا يرمي (تعطيل التسجيل آمن)', () async {
    ErrorBoundary.logDirectory = null;
    await ErrorBoundary.record(Exception('بلا-ملف'), StackTrace.current);
    expect(true, isTrue);
  });
}
