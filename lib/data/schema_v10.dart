/// مخطط الإصدار العاشر (v10) — تصحيح تصنيف قائم فقط، **بلا حذف ولا إعادة إنشاء**.
///
/// سبب الإصدار: إصدار 1.3.4+34 كان يحفظ القسم فارغاً (الافتراضي «السلع») رغم
/// اختيار المستخدم، فلم تظهر المنتجات في استمارة الترقيم. هذا الترحيل يعيد
/// تصنيف **نفس الصفوف** (نفس UUID والكمية والسعر والصور):
///  1. منتج في «السلع» وله `plate_role` ترقيم/كاج ⇒ يُنقل إلى قسمه الصحيح.
///  2. منتج في «الترقيم» بلا دور صالح ⇒ `plate`.
///  3. منتج في «الكاج» بلا دور صالح ⇒ `cage_car`.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV10 {
  const SchemaV10._();

  static const int version = 10;

  static Future<void> migrate(DatabaseExecutor db) async {
    // 1) نقل المنتجات المصنّفة خطأً إلى القسم الذي يفرضه دورها.
    await db.rawUpdate('''
      UPDATE goods_items
         SET section = CASE
               WHEN plate_role = 'plate' OR plate_role = 'extra' THEN 'plates'
               ELSE 'cages'
             END
       WHERE section = 'goods'
         AND plate_role IN ('plate','extra','cage_car','cage_moto','cage_logo','logo')
    ''');

    // 2) ضبط الدور الافتراضي داخل كل قسم عندما يكون فارغاً/غير متوافق.
    await db.rawUpdate('''
      UPDATE goods_items
         SET plate_role = 'plate'
       WHERE section = 'plates' AND plate_role NOT IN ('plate','extra')
    ''');
    await db.rawUpdate('''
      UPDATE goods_items
         SET plate_role = 'cage_car'
       WHERE section = 'cages'
         AND plate_role NOT IN ('cage_car','cage_moto','cage_logo','logo')
    ''');

    // 3) لا أدوار ترقيم داخل قسم «السلع» (منع الخلط).
    await db.rawUpdate('''
      UPDATE goods_items SET plate_role = ''
       WHERE section = 'goods' AND plate_role <> ''
    ''');
  }
}
