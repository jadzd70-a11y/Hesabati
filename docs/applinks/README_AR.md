# تجهيز `jadzd70-a11y.github.io` — ملفات جاهزة وخطوات من الهاتف

**الهدف:** استضافة `/.well-known/assetlinks.json` على جذر نطاق نملكه، فيصبح رابط الاسترجاع
**Android App Link موثّقاً** ويفتح Hesabati مباشرة بلا متصفح.

| الملف | المحتوى | لماذا |
|---|---|---|
| `.well-known/assetlinks.json` | الحزمة `ma.hesabati.preview` + بصمة الشهادة | **إلزامي** — به تُصبح App Links Verified |
| `.nojekyll` | سطر فارغ | **إلزامي** — بدونه GitHub Pages (Jekyll) يتجاهل مجلد `.well-known` فيرجع 404 |
| `auth-callback/index.html` | صفحة عربية بسيطة | احتياطي: إن لم يفتح المتصفح التطبيق، يظهر زر واحد |
| `index.html` | صفحة تعريفية | اختياري |
| `README.md` | وصف قصير | اختياري |

> **تنبيه مهم:** رفع ملف ZIP إلى GitHub **لا يفكّ ضغطه**. الـZIP موجود لتنقل الملفات إلى هاتفك وتستخرجها؛
> أما الرفع فيتم بإنشاء كل ملف **بمساره** (الشرح أدناه).

---

## الملفات (للنسخ المباشر)

`assetlinks.json`:
```json
[
  {
    "relation": ["delegate_permission/common.handle_all_urls"],
    "target": {
      "namespace": "android_app",
      "package_name": "ma.hesabati.preview",
      "sha256_cert_fingerprints": [
        "89:25:DC:7E:10:BA:55:74:43:E6:5C:1F:94:EA:47:CB:D6:F8:2B:D2:EB:55:9E:4B:61:AB:51:F1:FE:8F:04:51"
      ]
    }
  }
]
```

روابط جاهزة تفتحها من متصفح الهاتف وتنسخ منها:
- `https://raw.githubusercontent.com/jadzd70-a11y/Hesabati/arena/a2fb9b3b-hesabati/docs/applinks/site/.well-known/assetlinks.json`
- `https://raw.githubusercontent.com/jadzd70-a11y/Hesabati/arena/a2fb9b3b-hesabati/docs/applinks/site/auth-callback/index.html`

---

## الخطوات من الهاتف (GitHub على المتصفح)

### 1) إنشاء المستودع
1. افتح `github.com` وسجّل الدخول.
2. زر **+** أعلى اليمين ← **New repository**.
3. الاسم **بالضبط**: `jadzd70-a11y.github.io` (لاحظ النقطة قبل github).
4. **Public** ← فعّل **Add a README file** ← **Create repository**.

### 2) ملف `.nojekyll` (إلزامي)
1. داخل المستودع: **Add file** ← **Create new file**.
2. في خانة الاسم اكتب: `.nojekyll`
3. في المحتوى اكتب سطراً واحداً فارغاً (اضغط Enter مرة).
4. **Commit changes** ← **Commit changes** (على الفرع `main`).

### 3) ملف `assetlinks.json` في مجلد `.well-known` (الملف الحاسم)
1. **Add file** ← **Create new file**.
2. في خانة الاسم اكتب بالضبط:
   ```
   .well-known/assetlinks.json
   ```
   (كتابة `/` داخل الاسم تُنشئ المجلد تلقائياً — لا تحتاج خطوة إضافية.)
3. الصق محتوى JSON أعلاه كما هو.
4. **Commit changes**.

### 4) صفحة الاحتياط `auth-callback/index.html` (مستحسنة)
1. **Add file** ← **Create new file**.
2. الاسم: `auth-callback/index.html`
3. الصق محتوى الملف من رابط raw أعلاه (انسخ الكل).
4. **Commit changes**.

### 5) تفعيل GitHub Pages
1. **Settings** (آخر التبويبات) ← **Pages**.
2. **Source:** Deploy from a branch.
3. **Branch:** `main` · **Folder:** `/ (root)` ← **Save**.
4. انتظر 1–2 دقيقة (تظهر رسالة «Your site is live at …»).

### 6) تحقّق سريع من الهاتف
افتح في المتصفح:
```
https://jadzd70-a11y.github.io/.well-known/assetlinks.json
```
المتوقع: يظهر JSON فيه `"ma.hesabati.preview"` والبصمة أعلاه.
إن ظهر 404: تأكد من وجود `.nojekyll`، وانتظر دقيقة إضافية، ثم أعد التحميل.

---

## بعد نشر الملفات — ماذا أفعل أنا

1. أتحقق فعلياً بطلب HTTPS من CI (يجب `200` + `application/json` + الحزمة + البصمة).
2. حينها فقط أغيّر إعدادات Supabase:
   - `redirect_to = https://jadzd70-a11y.github.io/auth-callback`
   - إضافته إلى `uri_allow_list` (مع إبقاء الرابط الحالي).
   - **لا بيانات ولا مفاتيح ولا توقيع يتغيّر.**
3. يصبح النطاق Verified تلقائياً على الهاتف (الـAPK الحالي يعلن `autoVerify` لهذا النطاق بالفعل).

### تحقّق على الهاتف بدون adb
- **الإعدادات** ← **التطبيقات** ← **Hesabati** ← **فتح افتراضياً** ← **الروابط الموثّقة**:
  يجب أن يظهر `jadzd70-a11y.github.io` كـ«موثّق».
- أو افتح `https://jadzd70-a11y.github.io/auth-callback` من Chrome: إن كان موثّقاً يفتح التطبيق مباشرة بلا قائمة اختيار.

### وإن توفّر adb (حاسوب)
```
adb shell pm verify-app-links --re-verify ma.hesabati.preview
adb shell pm get-app-links ma.hesabati.preview   # المتوقع: verified
```

---

## الحالة الحالية (مقاسة، 2026-12-13)

| العنوان | HTTP | ملاحظة |
|---|---|---|
| `https://ivdkenslvyvlzkggvpjq.supabase.co/.well-known/assetlinks.json` | **404** | لا نتحكم بجذر نطاق Supabase |
| `https://jadzd70-a11y.github.io/.well-known/assetlinks.json` | **404** | المستودع لم يُنشأ بعد |

⇒ App Links **غير موثّقة** حتى تنشر الملفات. ولا نعتبر استعادة كلمة المرور مكتملة قبل نجاح ضغط
«Reset password» من Gmail وفتح Hesabati على هاتف حقيقي.

<!-- audit 2026-12-13T17:54:50Z -->
