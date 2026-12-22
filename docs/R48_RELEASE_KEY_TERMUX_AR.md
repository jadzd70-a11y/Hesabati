# R48 — مفتاح Release الرسمي على الهاتف (Termux) — تسلسل التنفيذ

**الغرض:** إنشاء مفتاح التوقيع الرسمي الدائم `hesabati_release` مرة واحدة، وحفظه، وتجهيز
الأسرار لرفعها إلى GitHub — **بلا بناء APK وبلا تعديل Supabase وبلا كشف أي قيمة**.

**قواعد ثابتة:**
- كلمة المرور لا تُكتب في المحادثة ولا في أي أمر طرفية. `keytool` يسأل عنها بلا إظهارها.
- ملف المفتاح `.jks` محجوب عن Git مسبقاً؛ لا يُرفع إلى المستودع أبداً.
- **Preview لا يُمسّ**: لا حذف، لا تغيير بيانات أو حساب، ولا إعادة تثبيت.
- التنفيذ **أمر واحد في كل مرة** بانتظار التأكيد.

السطور التالية مرجع فقط؛ التنفيذ يتم خطوة بخطوة بموافقة المستخدم بعد كل أمر.

---

## 1) تثبيت الأدوات

```bash
pkg update -y && pkg install -y openjdk-17 coreutils
```

- الحجم ~150–250 ميغابايت: يُفضّل Wi‑Fi.
- إن لم يوجد `openjdk-17` في المستودع، البديل: `pkg install -y openjdk-21 coreutils`.

للتحقق:

```bash
java -version && keytool -help >/dev/null 2>&1 && echo TOOLS_OK
```

---

## 2) إنشاء المفتاح الدائم `hesabati_release`

```bash
cd ~ && keytool -genkeypair -v \
  -keystore hesabati-release.jks -storetype JKS \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -alias hesabati_release \
  -dname "CN=Hesabati Official, OU=Mobile, O=Hesabati, L=Fes, ST=Fes-Meknes, C=MA"
```

- يسأل: «Enter keystore password» مرتين ← اكتب كلمة مرور قوية (8 أحرف على الأقل).
- ثم «Enter key password for <hesabati_release>» ← **اضغط Enter** فقط (كي تكون كلمة مرور
  المفتاح هي نفسها، وهو ما يتوقّعه البناء).
- تحذير `JKS keystore uses a proprietary format` **طبيعي ولا يعني خطأ**.
- سجّل كلمة المرور في مكان آمن **خارج الهاتف** (ورقة أو مدير كلمات مرور).
- تحقّق: `ls -l ~/hesabati-release.jks` (الحجم عادة 3–5 كيلوبايت).

---

## 3) استخراج بصمة SHA‑256 للشهادة (بيانات عامة، ليست سراً)

```bash
keytool -list -v -keystore ~/hesabati-release.jks -alias hesabati_release | grep -i "SHA256:"
```

تخرج بصمة بالشكل `AA:BB:CC:…` (32 بايت). تُستخدم في:
- السر `EXPECTED_CERT_SHA256` (يمنع أي مفتاح آخر من البناء).
- `assetlinks.json` للحزمة الرسمية (B4) — بعد موافقة منفصلة.

---

## 4) نسختان احتياطيتان آمنتان

```bash
termux-setup-storage          # مرة واحدة، ثم اسمح بالوصول
cp ~/hesabati-release.jks ~/storage/downloads/hesabati-release.jks
sha256sum ~/hesabati-release.jks
```

ثم أنشئ نسختين **خارج الهاتف** من الملف الموجود في `Download`:
1. تخزين سحابي خاص بك (Drive/Keeping) — ملف فقط، بلا كلمة مرور في نفس المكان.
2. ذاكرة خارجية/SD أو حاسوب لاحقاً (إن توفّر).

**فقدان هذا الملف = عدم القدرة على تحديث التطبيق مستقبلاً إلى الأبد.** احتفظ بكلمة المرور
منفصلة عن الملف.

---

## 5) تجهيز الأسرار لرفعها إلى GitHub (أنت ترفعها، لا أنا)

```bash
base64 -w0 ~/hesabati-release.jks > ~/hesabati-release.b64
wc -c ~/hesabati-release.b64        # الحجم فقط — لا تطبع المحتوى
```

ثم من متصفح الهاتف: `github.com/jadzd70-a11y/Hesabati` → **Settings → Secrets and variables →
Actions**. الأسماء والقيم:

| الاسم | القيمة |
|---|---|
| `KEYSTORE_BASE64` | كامل محتوى `hesabati-release.b64` (سطر واحد) |
| `KEYSTORE_PASSWORD` | كلمة مرور المخزن |
| `KEY_ALIAS` | `hesabati_release` |
| `KEY_PASSWORD` | نفس كلمة مرور المخزن (لأننا ضغطنا Enter) |
| `EXPECTED_CERT_SHA256` | البصمة من الخطوة 3 (اختياري لكن مستحسن) |

الأربعة الأولى **تُستبدل** القيم الموجودة حالياً (قيم تجريبية غير صالحة — انظر R47 §8).
بعد الرفع:

```bash
rm -f ~/hesabati-release.b64
```

وامسح الحافظة (Clipboard) في الهاتف. لا تحذف `~/hesabati-release.jks` ولا نسخه الاحتياطية.

**بعد ذلك:** أشغّل أنا سير الفحص `release-preflight` للتأكد أن المفتاح يُفتح ويُخرج نفس البصمة —
ثم ننتقل إلى B3/B4 بعد موافقتك، ثم البناء بـ `publish=false`.
