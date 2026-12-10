import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// تدقيق RLS **ثابت** على ملفات SQL داخل المستودع — لا تنفيذ ولا اتصال بقاعدة.
///
/// القواعد الثلاث:
///  1) كل جدول في `public` يجب أن تكون RLS مُفعّلة عليه.
///  2) لا سياسة تسمح للجميع: أي `using (true)` مرفوض.
///  3) السياسات التي تسمح بالكتابة (`for all/insert/update`) يجب أن تحمل
///     `with check` — وإلا أمكن الكتابة باسم مستخدم آخر.
void main() {
  final files = <String>[
    'supabase/migrations/0001_hesabati_core.sql',
    'supabase/migrations/20261209_01_opaque_keyring_additive.sql',
    'supabase/migrations/20261212_01_opaque_flows.sql',
  ];

  String read(String rel) {
    final f = File(p.join(Directory.current.path, rel));
    expect(f.existsSync(), isTrue, reason: 'ملف SQL مفقود: $rel');
    return f.readAsStringSync().toLowerCase();
  }

  String allSql() => files.map(read).join('\n');

  List<String> createdTables(String sql) {
    final re = RegExp(r'create table if not exists public\.([a-z_]+)');
    return re.allMatches(sql).map((m) => m.group(1)!).toSet().toList();
  }

  test('كل جدول منشأ في public له RLS مُفعّلة', () {
    final sql = allSql();
    final tables = createdTables(sql);
    expect(tables, isNotEmpty, reason: 'لم يُعثر على جداول — الملفات تغيّرت؟');
    for (final t in tables) {
      final enabled = RegExp(
        'alter table public\\.$t\\s+enable row level security',
      ).hasMatch(sql);
      final revoked = RegExp(
        'revoke all on public\\.$t from anon, authenticated',
      ).hasMatch(sql);
      expect(enabled || revoked, isTrue,
          reason: 'الجدول $t بلا RLS ولا منع وصول صريح');
    }
  });

  test('لا سياسة مفتوحة للجميع (using (true) أو with check (true))', () {
    final sql = allSql();
    expect(RegExp(r'using\s*\(\s*true\s*\)').hasMatch(sql), isFalse);
    expect(RegExp(r'with check\s*\(\s*true\s*\)').hasMatch(sql), isFalse);
  });

  test('كل سياسة كتابة تحمل with check مربوطاً بـ auth.uid()', () {
    final sql = allSql();
    final policyRe = RegExp(
      r'create policy\s+([a-z0-9_]+)\s+on\s+public\.([a-z_]+)\s+for\s+(all|insert|update)[^;]*;',
      multiLine: true,
    );
    final matches = policyRe.allMatches(sql).toList();
    expect(matches, isNotEmpty, reason: 'لا سياسات كتابة — تغيّر المخطط؟');
    for (final m in matches) {
      final body = m.group(0)!;
      expect(body.contains('with check'), isTrue,
          reason: 'السياسة ${m.group(1)} تسمح بالكتابة بلا with check');
      expect(body.contains('auth.uid() = user_id'), isTrue,
          reason: 'السياسة ${m.group(1)} غير مربوطة بمالك الصف');
    }
  });

  test('جداول الخادم فقط (بلا سياسات عميل) مسحوبة الصلاحيات صراحةً', () {
    final sql = read('supabase/migrations/20261212_01_opaque_flows.sql');
    expect(sql.contains('revoke all on public.opaque_flows from anon, authenticated'),
        isTrue);
    // ولا سياسة تُعطي العميل وصولاً.
    expect(RegExp(r'create policy[^;]*on public\.opaque_flows').hasMatch(sql),
        isFalse);
  });
}
