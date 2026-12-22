# `jadzd70-a11y.github.io` — مطلوب ملف واحد فقط

**الهدف:** أن يفتح ضغط الرابط من Gmail تطبيق Hesabati مباشرة، بلا صفحة وسيط وبلا زر.

القاعدة: المسار `https://jadzd70-a11y.github.io/auth-callback` **ليس صفحة ويب**.
لا ننشر عليه أي HTML. أندرويد يتعرّف على الرابط من `assetlinks.json` ويسلّمه للتطبيق
قبل أن يطلب أي صفحة.

| الملف | مطلوب؟ | لماذا |
|---|---|---|
| `.well-known/assetlinks.json` | ✅ إلزامي | به يصبح النطاق موثّقاً (Verified App Link) |
| `.nojekyll` | ✅ إلزامي | بدونه Jekyll يتجاهل مجلد `.well-known` فيرجع 404 |
| `auth-callback/index.html` | ❌ **يجب حذفه** | أي صفحة = وسيط وزر = ممنوع في هذا التصميم |
| `index.html` / `README.md` | اختياري | لا علاقة لهما بالمسار |

## إن كنت نشرت الصفحة سابقاً — احذفها

من الهاتف في مستودع `jadzd70-a11y.github.io`:
1. افتح مجلد `auth-callback`.
2. اضغط `index.html` ← أيقونة الحذف (سلة المهملات) ← **Delete file**.
   GitHub يحذف المجلد الفارغ تلقائياً.
3. انتظر دقيقة (إعادة نشر Pages).

لماذا؟ لأن وجود الصفحة يعني عرضها على أي جهاز لم يكتمل توثيقه — وهذا هو السلوك
الذي نُلغيـه نهائياً.

---


<!-- applink verify 2026-12-13T22:25:03Z -->

---

## إضافة الحزمة الرسمية (`ma.hesabati.app`)

بعد إنشاء مفتاح Release الرسمي، صار `assetlinks.json` يحمل **حزمتين**: المعاينة (كما هي) والرسمية.
البصمة لا تُخترع — تُشتق من الشهادة:

```bash
python3 tools/make_assetlinks.py --fingerprint "<SHA256 من keytool -list -v>" --write
python3 tools/make_assetlinks.py --check
```

ثم يُنشر نفس المحتوى في مستودع `jadzd70-a11y/jadzd70-a11y.github.io` (فرع `main`).
حذف حزمة المعاينة ممنوع: النسخة المثبتة على الهاتف تعمل بروابطها.
